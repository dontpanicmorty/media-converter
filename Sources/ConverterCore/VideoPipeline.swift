import Foundation
import AVFoundation
import CoreImage

/// Video output (MP4 / MOV / M4V): decode → Core Image edits → H.264 / HEVC / ProRes with AAC / ALAC / PCM audio.
enum VideoPipeline {
    static func run(_ req: ConversionRequest, source: Source, tags: Tags, to out: URL,
                    task: ConversionTask, progress: @escaping Converter.Progress) async throws -> String {
        guard let videoTrack = source.videoTracks.first else { throw MediaError.noVideo }
        let vs = req.profile.video ?? VideoSettings(codec: .h264)
        let (natural, transform, nominalFPS) = try await videoTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let oriented = CGRect(origin: .zero, size: natural).applying(transform).size
        let sourceSize = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        let renderSize = FrameProcessor.outputSize(source: sourceSize, edits: req.edits, video: vs)
        let fps = vs.frameRate ?? (nominalFPS > 0 ? Double(nominalFPS) : 30)
        let range = source.timeRange(req.edits)

        let processor = FrameProcessor(edits: req.edits, renderSize: renderSize, zoomMode: req.edits.zoomMode ?? vs.zoomMode)
        let composition = AVMutableVideoComposition(asset: source.asset) { request in
            request.finish(with: processor.process(request.sourceImage), context: nil)
        }
        composition.renderSize = renderSize
        composition.frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 600_000)

        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = range
        let videoOut = AVAssetReaderVideoCompositionOutput(
            videoTracks: source.videoTracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOut.videoComposition = composition
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)

        let fileType: AVFileType = req.profile.container == .mov ? .mov : req.profile.container == .m4v ? .m4v : .mp4
        let writer = try AVAssetWriter(outputURL: out, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true

        let codecType: AVVideoCodecType = switch vs.codec {
        case .h264: .h264
        case .hevc: .hevc
        case .prores422: .proRes422
        case .prores4444: .proRes4444
        }
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: Int(renderSize.width),
            AVVideoHeightKey: Int(renderSize.height),
        ]
        var bitrate = 0
        if vs.codec.usesBitrate {
            let bpp = vs.codec == .hevc ? 0.06 : 0.1
            bitrate = vs.bitrate ?? Int(Double(renderSize.width * renderSize.height) * fps * bpp)
            var props: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalKey: max(1, Int((fps * 2).rounded())),
            ]
            if vs.codec == .h264 { props[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            videoSettings[AVVideoCompressionPropertiesKey] = props
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else {
            throw MediaError.unsupported("\(req.profile.container.displayName) can't hold \(vs.codec.displayName) at \(Int(renderSize.width))×\(Int(renderSize.height)).")
        }
        writer.add(videoIn)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(videoOut, videoIn)]

        // Audio
        var audioDetail = "no audio"
        if let audioTrack = source.audioTrack {
            let fds = try await audioTrack.load(.formatDescriptions)
            let asbd = fds.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let srcRate = asbd?.mSampleRate ?? 48000
            let srcCh = Int(asbd?.mChannelsPerFrame ?? 2)
            var codec = req.profile.audio.codec
            if codec == .matchSource || !req.profile.container.allowedAudioCodecs.contains(codec) { codec = .aac }
            let rate = AudioMath.rate(for: codec, requested: req.profile.audio.sampleRate, source: srcRate)
            let ch = req.profile.audio.channels ?? min(srcCh, 2)
            let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: ch,
                                      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                      AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            let audioOut = AVAssetReaderAudioMixOutput(audioTracks: [audioTrack], audioSettings: pcm)
            if req.edits.volume != 1 {
                let mix = AVMutableAudioMix()
                let p = AVMutableAudioMixInputParameters(track: audioTrack)
                p.setVolume(Float(max(0, req.edits.volume)), at: .zero)
                mix.inputParameters = [p]
                audioOut.audioMix = mix
            }
            reader.add(audioOut)
            var s: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: ch,
                                    AVChannelLayoutKey: AudioPipeline.channelLayoutData(ch)]
            switch codec {
            case .alac:
                s[AVFormatIDKey] = kAudioFormatAppleLossless; s[AVEncoderBitDepthHintKey] = 16
                audioDetail = "ALAC"
            case .pcm:
                let d = req.profile.audio.bitDepth ?? 16
                s[AVFormatIDKey] = kAudioFormatLinearPCM; s[AVLinearPCMBitDepthKey] = d
                s[AVLinearPCMIsFloatKey] = d == 32; s[AVLinearPCMIsBigEndianKey] = false; s[AVLinearPCMIsNonInterleaved] = false
                audioDetail = "PCM \(d)-bit"
            default:
                let br = AudioMath.aacBitrate(requested: req.profile.audio.bitrate, codec: codec, channels: ch,
                                              sourceBitrate: 0, sourceLossless: true)
                s[AVFormatIDKey] = codec == .heAAC ? kAudioFormatMPEG4AAC_HE : kAudioFormatMPEG4AAC
                s[AVEncoderBitRateKey] = br
                audioDetail = "\(codec == .heAAC ? "HE-AAC" : "AAC") \(br / 1000) kbps"
            }
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: s)
            audioIn.expectsMediaDataInRealTime = false
            if writer.canAdd(audioIn) {
                writer.add(audioIn)
                pairs.append((audioOut, audioIn))
            } else {
                throw MediaError.unsupported("\(req.profile.container.displayName) can't hold this audio setting (\(audioDetail)).")
            }
        }

        // Subtitles / text tracks, copied as-is.
        if req.edits.keepSubtitles, !source.subtitleTracks.isEmpty, !req.edits.hasTrim {
            for t in source.subtitleTracks {
                guard let hint = try await t.load(.formatDescriptions).first else { continue }
                let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
                let i = AVAssetWriterInput(mediaType: t.mediaType, outputSettings: nil, sourceFormatHint: hint)
                if reader.canAdd(o), writer.canAdd(i) { reader.add(o); writer.add(i); pairs.append((o, i)) }
            }
        }

        if req.profile.container == .mov {
            writer.metadata = quickTimeItems(tags)
        } else {
            writer.metadata = MetadataWriter.iTunesItems(Tags.withoutArtwork(tags))
        }

        guard reader.startReading() else { throw MediaError.failed("Decoding failed: \(reader.error?.localizedDescription ?? "")") }
        guard writer.startWriting() else { throw MediaError.failed("Encoding failed: \(writer.error?.localizedDescription ?? "")") }
        writer.startSession(atSourceTime: range.start)
        await Pump.run(reader: reader, pairs: pairs, task: task, onTime: Pump.progressReporter(range: range, progress: progress))
        try await Pump.finish(reader: reader, writer: writer, task: task)

        let rate = vs.codec.usesBitrate ? " · \(String(format: "%.1f", Double(bitrate) / 1_000_000)) Mbps" : ""
        return "\(vs.codec.displayName) \(Int(renderSize.width))×\(Int(renderSize.height)) · \(String(format: "%g", (fps * 100).rounded() / 100)) fps\(rate) · \(audioDetail)"
    }

    private static func quickTimeItems(_ t: Tags) -> [AVMetadataItem] {
        var out: [AVMetadataItem] = []
        func add(_ id: AVMetadataIdentifier, _ v: String?) {
            guard let v, !v.isEmpty else { return }
            let m = AVMutableMetadataItem(); m.identifier = id; m.value = v as NSString; out.append(m)
        }
        add(.quickTimeMetadataTitle, t.title)
        add(.quickTimeMetadataArtist, t.artist)
        add(.quickTimeMetadataAlbum, t.album)
        add(.quickTimeMetadataGenre, t.genre)
        add(.quickTimeMetadataYear, t.year)
        add(.quickTimeMetadataComment, t.comment)
        add(.quickTimeMetadataSoftware, "Media Converter")
        return out
    }
}

extension Tags {
    /// Cover art in a video file can be mistaken for an extra video track by some players.
    static func withoutArtwork(_ t: Tags) -> Tags { var c = t; c.artwork = nil; return c }
}
