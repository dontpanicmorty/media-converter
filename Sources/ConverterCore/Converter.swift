import Foundation
import AVFoundation
import AudioToolbox
import CoreImage

public struct ConversionRequest: Sendable {
    /// One file, or several to merge into one output (in order).
    public var inputs: [URL]
    public var output: URL
    public var profile: Profile
    public var edits: EditOptions
    public var metadata: MetadataOptions

    public init(inputs: [URL], output: URL, profile: Profile, edits: EditOptions = EditOptions(), metadata: MetadataOptions = MetadataOptions()) {
        self.inputs = inputs; self.output = output; self.profile = profile; self.edits = edits; self.metadata = metadata
    }
}

public struct ConversionResult: Sendable {
    public var output: URL
    /// Human-readable description of what was written, e.g. "AAC 256 kbps · 44.1 kHz".
    public var detail: String
}

/// Lets a running conversion be stopped from another thread.
public final class ConversionTask: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

public enum Converter {
    public typealias Progress = @Sendable (Double) -> Void

    public static func convert(_ req: ConversionRequest, task: ConversionTask = ConversionTask(),
                               progress: @escaping Progress = { _ in }) async throws -> ConversionResult {
        guard !req.inputs.isEmpty else { throw MediaError.failed("No input files.") }
        let fm = FileManager.default
        try fm.createDirectory(at: req.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Write to a hidden temporary file next to the target and move it into place when complete.
        // Work in a private temporary folder on the same volume, then move the finished file into place,
        // so a cancelled or failed conversion never leaves half-written files (or encoder scratch files) behind.
        let workDir = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: req.output.deletingLastPathComponent(), create: true))
            ?? fm.temporaryDirectory.appendingPathComponent("MediaConverter-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        let partial = workDir.appendingPathComponent("output.\(req.output.pathExtension)")

        let source = try await Source.make(req.inputs, audioTrackIndex: req.edits.audioTrack)
        let tags = req.metadata.copyTags || req.metadata.embedArtwork
            ? await MetadataReader.read(asset: source.firstAsset, url: req.inputs[0], options: req.metadata)
            : Tags()

        let detail: String
        if req.profile.isVideo {
            detail = try await VideoPipeline.run(req, source: source, tags: tags, to: partial, task: task, progress: progress)
        } else {
            detail = try await AudioPipeline.run(req, source: source, tags: tags, to: partial, task: task, progress: progress)
        }
        if task.isCancelled { throw MediaError.cancelled }
        if fm.fileExists(atPath: req.output.path) { try fm.removeItem(at: req.output) }
        try fm.moveItem(at: partial, to: req.output)
        progress(1)
        return ConversionResult(output: req.output, detail: detail)
    }

    /// Output URL for an input given an output folder (nil = next to the source) and optional mirrored root.
    public static func outputURL(for input: URL, container: Container, outputFolder: URL?, mirrorRoot: URL?) -> URL {
        let name = input.deletingPathExtension().lastPathComponent + "." + container.fileExtension
        guard let outputFolder else { return input.deletingLastPathComponent().appendingPathComponent(name) }
        var dir = outputFolder
        if let root = mirrorRoot {
            let rootPath = root.standardizedFileURL.path
            let parent = input.deletingLastPathComponent().standardizedFileURL.path
            if parent.hasPrefix(rootPath) {
                let rel = String(parent.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !rel.isEmpty { dir = dir.appendingPathComponent(rel, isDirectory: true) }
            }
        }
        return dir.appendingPathComponent(name)
    }

    /// Adds " (2)", " (3)" … until the name is free.
    public static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for i in 2... {
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(i)).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }
}

// MARK: - Source

struct Source {
    let asset: AVAsset
    let firstAsset: AVAsset
    let audioTrack: AVAssetTrack?
    let videoTracks: [AVAssetTrack]
    let subtitleTracks: [AVAssetTrack]
    let duration: CMTime
    let isMerged: Bool
    let firstURL: URL

    static func make(_ inputs: [URL], audioTrackIndex: Int?) async throws -> Source {
        let first = AVURLAsset(url: inputs[0], options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if inputs.count == 1 {
            let (tracks, duration, readable) = try await first.load(.tracks, .duration, .isReadable)
            guard readable else { throw MediaError.unreadable("macOS has no decoder for \(inputs[0].lastPathComponent)") }
            let audio = tracks.filter { $0.mediaType == .audio }
            let idx = min(max(audioTrackIndex ?? 0, 0), max(audio.count - 1, 0))
            return Source(asset: first, firstAsset: first, audioTrack: audio.isEmpty ? nil : audio[idx],
                          videoTracks: tracks.filter { $0.mediaType == .video },
                          subtitleTracks: tracks.filter { [.subtitle, .text, .closedCaption].contains($0.mediaType) },
                          duration: duration, isMerged: false, firstURL: inputs[0])
        }
        // Merge: concatenate every input's first video track and chosen audio track.
        let comp = AVMutableComposition()
        let compVideo = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let compAudio = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        var sawVideo = false, sawAudio = false
        for url in inputs {
            let a = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let (tracks, duration) = try await a.load(.tracks, .duration)
            let range = CMTimeRange(start: .zero, duration: duration)
            if let v = tracks.first(where: { $0.mediaType == .video }) {
                let (vr, transform) = try await v.load(.timeRange, .preferredTransform)
                try compVideo?.insertTimeRange(CMTimeRange(start: vr.start, duration: min(vr.duration, duration)), of: v, at: cursor)
                if !sawVideo { compVideo?.preferredTransform = transform }
                sawVideo = true
            }
            let audio = tracks.filter { $0.mediaType == .audio }
            if !audio.isEmpty {
                let t = audio[min(max(audioTrackIndex ?? 0, 0), audio.count - 1)]
                let ar = try await t.load(.timeRange)
                try compAudio?.insertTimeRange(CMTimeRange(start: ar.start, duration: min(ar.duration, duration)), of: t, at: cursor)
                sawAudio = true
            }
            cursor = cursor + range.duration
        }
        if !sawVideo, let compVideo { comp.removeTrack(compVideo) }
        if !sawAudio, let compAudio { comp.removeTrack(compAudio) }
        return Source(asset: comp, firstAsset: first, audioTrack: sawAudio ? compAudio : nil,
                      videoTracks: sawVideo ? [compVideo].compactMap { $0 } : [], subtitleTracks: [],
                      duration: cursor, isMerged: true, firstURL: inputs[0])
    }

    func timeRange(_ edits: EditOptions) -> CMTimeRange {
        let total = duration.seconds
        let start = max(0, min(edits.trimStart ?? 0, total))
        let end = max(start, min(edits.trimEnd ?? total, total))
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                           end: CMTime(seconds: end, preferredTimescale: 600))
    }
}

// MARK: - Shared helpers

enum Pump {
    /// Moves samples from reader outputs to writer inputs, interleaving them as AVAssetWriter requires.
    static func run(reader: AVAssetReader, pairs: [(AVAssetReaderOutput, AVAssetWriterInput)], task: ConversionTask,
                    onTime: @escaping @Sendable (CMTime) -> Void) async {
        let group = DispatchGroup()
        for (i, pair) in pairs.enumerated() {
            let (output, input) = pair
            group.enter()
            let queue = DispatchQueue(label: "pump.\(i)")
            var done = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !done else { return }
                while input.isReadyForMoreMediaData {
                    guard !task.isCancelled, reader.status == .reading,
                          let sample = output.copyNextSampleBuffer() else {
                        done = true; input.markAsFinished(); group.leave(); return
                    }
                    let t = CMSampleBufferGetPresentationTimeStamp(sample)
                    if !input.append(sample) {
                        done = true; input.markAsFinished(); group.leave(); return
                    }
                    if t.isValid { onTime(t) }
                }
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { c.resume() }
        }
    }

    static func finish(reader: AVAssetReader, writer: AVAssetWriter, task: ConversionTask) async throws {
        if task.isCancelled {
            reader.cancelReading(); writer.cancelWriting(); throw MediaError.cancelled
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw MediaError.failed("Decoding failed: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        if writer.status == .failed {
            reader.cancelReading()
            throw MediaError.failed("Encoding failed: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw MediaError.failed("Encoding failed: \(writer.error?.localizedDescription ?? "unknown error")")
        }
    }

    static func progressReporter(range: CMTimeRange, progress: @escaping Converter.Progress) -> @Sendable (CMTime) -> Void {
        let total = max(range.duration.seconds, 0.001)
        let start = range.start.seconds
        let state = ProgressState()
        return { t in
            let p = min(max((t.seconds - start) / total, 0), 0.999)
            let report = state.advance(to: p)
            if report { progress(p) }
        }
    }
}

enum AudioMath {
    static let aacRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

    static func rate(for codec: AudioCodec, requested: Double?, source: Double) -> Double {
        let r = requested ?? source
        switch codec {
        case .aac, .heAAC, .matchSource:
            if aacRates.contains(r) { return codec == .heAAC ? max(r, 32000) : r }
            if r > 48000 { return r.truncatingRemainder(dividingBy: 44100) == 0 ? 44100 : 48000 }
            let nearest = aacRates.min(by: { abs($0 - r) < abs($1 - r) }) ?? 44100
            return codec == .heAAC ? max(nearest, 32000) : nearest
        case .opus:
            return [8000, 12000, 16000, 24000, 48000].min(by: { abs($0 - r) < abs($1 - r) }) ?? 48000
        default:
            return min(r, 384000)
        }
    }

    static func aacBitrate(requested: Int?, codec: AudioCodec, channels: Int, sourceBitrate: Double, sourceLossless: Bool) -> Int {
        if codec == .heAAC {
            let b = requested ?? (channels == 1 ? 32_000 : 64_000)
            return min(b, channels == 1 ? 48_000 : 80_000)
        }
        if codec == .opus { return min(requested ?? 128_000, 256_000 * channels) }
        let auto = !sourceLossless && sourceBitrate > 0 && sourceBitrate < 160_000 ? 192_000 : 256_000
        let b = requested ?? (channels == 1 ? auto / 2 : auto)
        return min(max(b, 32_000), channels == 1 ? 256_000 : 320_000)
    }

    static func depth(requested: Int?, source: Int, sourceLossless: Bool) -> Int {
        let d = requested ?? (sourceLossless ? source : 16)
        return d <= 16 ? 16 : d <= 24 ? 24 : 32
    }
}

final class ProgressState: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0
    /// True when progress moved at least half a percent since the last report.
    func advance(to p: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard p - last >= 0.005 else { return false }
        last = p
        return true
    }
}
