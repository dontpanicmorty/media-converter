import Foundation
import AVFoundation
import AudioToolbox

/// Audio output: M4A/M4B/M4R/WAV/AIFF/CAF through AVAssetWriter; FLAC and raw AAC (ADTS) through ExtAudioFile.
enum AudioPipeline {
    static func run(_ req: ConversionRequest, source: Source, tags: Tags, to out: URL,
                    task: ConversionTask, progress: @escaping Converter.Progress) async throws -> String {
        guard let track = source.audioTrack else { throw MediaError.noAudio }
        let fds = try await track.load(.formatDescriptions)
        guard let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else {
            throw MediaError.unreadable("unknown audio format")
        }
        let srcRate = asbd.mSampleRate
        let srcChannels = Int(asbd.mChannelsPerFrame)
        let srcLossless = MediaProbe.isLossless(asbd.mFormatID)
        let srcBitrate = Double(try await track.load(.estimatedDataRate))
        let srcDepth = srcLossless ? MediaProbe.sourceBitDepth(url: source.firstURL, asbd: asbd) : 16
        let settings = req.profile.audio
        let container = req.profile.container
        let range = source.timeRange(req.edits)

        var codec = settings.codec
        if codec == .matchSource {
            // Already AAC / ALAC in an MPEG-4 file: copy the audio untouched (no quality loss).
            let copyable = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatAppleLossless]
                .contains(asbd.mFormatID)
            if copyable, !source.isMerged, req.edits.volume == 1, settings.sampleRate == nil, settings.channels == nil,
               [.m4a, .m4b, .m4r].contains(container) {
                return try await passthrough(req, source: source, track: track, formatHint: fd, tags: tags, to: out,
                                             range: range, task: task, progress: progress,
                                             label: "\(MediaProbe.codecName(asbd.mFormatID)) copied without re-encoding")
            }
            codec = srcLossless ? .alac : .aac
        }

        let rate = AudioMath.rate(for: codec, requested: settings.sampleRate, source: srcRate)
        let channels = settings.channels ?? min(srcChannels, 2)
        let depth = AudioMath.depth(requested: settings.bitDepth, source: srcDepth, sourceLossless: srcLossless)
        let bitrate = AudioMath.aacBitrate(requested: settings.bitrate, codec: codec, channels: channels,
                                           sourceBitrate: srcBitrate, sourceLossless: srcLossless)

        // Decode to interleaved 32-bit float at the target rate / channel count.
        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = range
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: pcm)
        if req.edits.volume != 1 {
            let mix = AVMutableAudioMix()
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(Float(max(0, req.edits.volume)), at: .zero)
            mix.inputParameters = [p]
            output.audioMix = mix
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.failed("Can't decode the audio track.") }
        reader.add(output)

        let khz = String(format: "%g", (rate / 100).rounded() / 10)
        let detail: String
        switch codec {
        case .aac, .heAAC, .opus: detail = "\(codec == .opus ? "Opus" : codec == .aac ? "AAC" : "HE-AAC") \(bitrate / 1000) kbps · \(khz) kHz"
        case .alac: detail = "Apple Lossless · \(depth)-bit · \(khz) kHz"
        case .flac: detail = "FLAC · \(depth)-bit · \(khz) kHz"
        default: detail = "PCM · \(depth)-bit · \(khz) kHz"
        }

        if container.usesAssetWriter {
            let fileType: AVFileType = switch container {
            case .wav: .wav
            case .aiff: .aiff
            case .caf: .caf
            default: .m4a
            }
            let writer = try AVAssetWriter(outputURL: out, fileType: fileType)
            var s: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
            switch codec {
            case .aac: s[AVFormatIDKey] = kAudioFormatMPEG4AAC; s[AVEncoderBitRateKey] = bitrate
                s[AVEncoderAudioQualityKey] = AVAudioQuality.max.rawValue
            case .heAAC: s[AVFormatIDKey] = kAudioFormatMPEG4AAC_HE; s[AVEncoderBitRateKey] = bitrate
            case .opus: s[AVFormatIDKey] = kAudioFormatOpus; s[AVEncoderBitRateKey] = bitrate
            case .alac: s[AVFormatIDKey] = kAudioFormatAppleLossless; s[AVEncoderBitDepthHintKey] = depth
            default:
                s[AVFormatIDKey] = kAudioFormatLinearPCM; s[AVLinearPCMBitDepthKey] = depth
                s[AVLinearPCMIsFloatKey] = depth == 32; s[AVLinearPCMIsBigEndianKey] = container == .aiff
                s[AVLinearPCMIsNonInterleaved] = false
            }
            s[AVChannelLayoutKey] = channelLayoutData(channels)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: s)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else {
                throw MediaError.unsupported("\(container.displayName) can't hold \(codec.displayName) at \(khz) kHz / \(channels) ch / \(bitrate / 1000) kbps. Change the profile settings.")
            }
            writer.add(input)
            if container.supportsITunesMetadata { writer.metadata = MetadataWriter.iTunesItems(tags) }
            guard reader.startReading() else { throw MediaError.failed("Decoding failed: \(reader.error?.localizedDescription ?? "")") }
            guard writer.startWriting() else { throw MediaError.failed("Encoding failed: \(writer.error?.localizedDescription ?? "")") }
            writer.startSession(atSourceTime: range.start)
            await Pump.run(reader: reader, pairs: [(output, input)], task: task,
                           onTime: Pump.progressReporter(range: range, progress: progress))
            try await Pump.finish(reader: reader, writer: writer, task: task)
            return detail
        }

        // FLAC / ADTS via ExtAudioFile.
        try writeExtAudioFile(reader: reader, output: output, to: out, container: container, codec: codec,
                              rate: rate, channels: channels, depth: depth, bitrate: bitrate, range: range,
                              task: task, progress: progress)
        if container == .flac, req.metadata.copyTags || req.metadata.embedArtwork {
            try? MetadataWriter.writeFLACTags(tags, to: out)
        }
        return detail
    }

    private static func passthrough(_ req: ConversionRequest, source: Source, track: AVAssetTrack, formatHint: CMFormatDescription,
                                    tags: Tags, to out: URL, range: CMTimeRange, task: ConversionTask,
                                    progress: @escaping Converter.Progress, label: String) async throws -> String {
        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: out, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: formatHint)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw MediaError.failed("Can't copy this audio stream into M4A.") }
        writer.add(input)
        writer.metadata = MetadataWriter.iTunesItems(tags)
        guard reader.startReading(), writer.startWriting() else {
            throw MediaError.failed((reader.error ?? writer.error)?.localizedDescription ?? "Couldn't start")
        }
        writer.startSession(atSourceTime: range.start)
        await Pump.run(reader: reader, pairs: [(output, input)], task: task,
                       onTime: Pump.progressReporter(range: range, progress: progress))
        try await Pump.finish(reader: reader, writer: writer, task: task)
        return label
    }

    static func channelLayoutData(_ channels: Int) -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    private static func writeExtAudioFile(reader: AVAssetReader, output: AVAssetReaderOutput, to url: URL,
                                          container: Container, codec: AudioCodec, rate: Double, channels: Int,
                                          depth: Int, bitrate: Int, range: CMTimeRange, task: ConversionTask,
                                          progress: @escaping Converter.Progress) throws {
        var fileFormat = AudioStreamBasicDescription()
        fileFormat.mSampleRate = rate
        fileFormat.mChannelsPerFrame = UInt32(channels)
        let fileType: AudioFileTypeID
        switch codec {
        case .flac:
            fileType = kAudioFileFLACType
            fileFormat.mFormatID = kAudioFormatFLAC
            fileFormat.mFormatFlags = depth == 16 ? 1 : depth == 24 ? 3 : 4
        case .heAAC:
            fileType = kAudioFileAAC_ADTSType
            fileFormat.mFormatID = kAudioFormatMPEG4AAC_HE
        default:
            fileType = kAudioFileAAC_ADTSType
            fileFormat.mFormatID = kAudioFormatMPEG4AAC
        }
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &fileFormat)

        var fileRef: ExtAudioFileRef?
        var status = ExtAudioFileCreateWithURL(url as CFURL, fileType, &fileFormat, nil,
                                               AudioFileFlags.eraseFile.rawValue, &fileRef)
        guard status == noErr, let file = fileRef else {
            throw MediaError.unsupported("Can't create \(container.displayName) file at \(Int(rate)) Hz (error \(status)).")
        }
        var closed = false
        defer { if !closed { ExtAudioFileDispose(file) } }

        var client = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                         UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client)
        guard status == noErr else { throw MediaError.failed("Encoder setup failed (error \(status)).") }

        if codec == .aac || codec == .heAAC {
            var converter: AudioConverterRef?
            var csize = UInt32(MemoryLayout<AudioConverterRef?>.size)
            if ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &csize, &converter) == noErr, let converter {
                var br = UInt32(bitrate)
                AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
                var nilConfig: OpaquePointer? = nil
                ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig,
                                        UInt32(MemoryLayout<OpaquePointer?>.size), &nilConfig)
            }
        }

        guard reader.startReading() else { throw MediaError.failed("Decoding failed: \(reader.error?.localizedDescription ?? "")") }
        let report = Pump.progressReporter(range: range, progress: progress)
        while let sample = output.copyNextSampleBuffer() {
            if task.isCancelled { reader.cancelReading(); throw MediaError.cancelled }
            let frames = UInt32(CMSampleBufferGetNumSamples(sample))
            guard frames > 0 else { continue }
            var blockBuffer: CMBlockBuffer?
            var abl = AudioBufferList()
            let err = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sample, bufferListSizeNeededOut: nil, bufferListOut: &abl,
                bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                blockBufferOut: &blockBuffer)
            guard err == noErr else { throw MediaError.failed("Couldn't read decoded audio (error \(err)).") }
            status = ExtAudioFileWrite(file, frames, &abl)
            guard status == noErr else { throw MediaError.failed("Encoding failed (error \(status)).") }
            report(CMSampleBufferGetPresentationTimeStamp(sample))
        }
        if reader.status == .failed {
            throw MediaError.failed("Decoding failed: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        status = ExtAudioFileDispose(file)
        closed = true
        guard status == noErr else { throw MediaError.failed("Couldn't finish the file (error \(status)).") }
    }
}
