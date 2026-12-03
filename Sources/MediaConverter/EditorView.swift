import SwiftUI
import AVKit
import ConverterCore

@Observable @MainActor
final class PlayerModel {
    let player: AVPlayer
    var time: Double = 0
    private var observer: Any?

    init(url: URL) {
        player = AVPlayer(url: url)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.time = t.seconds.isFinite ? t.seconds : 0 }
        }
    }

    func seek(_ s: Double) {
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func tearDown() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .inline
        v.showsFrameSteppingButtons = true
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { v.player = player }
}

struct EditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var edits = EditOptions()
    @State private var player: PlayerModel?
    @State private var tab = "trim"
    @State private var preview: NSImage?
    @State private var previewTask: Task<Void, Never>?

    private var item: MediaItem? { model.selectedItems.first }
    private var isVideo: Bool { item?.info?.hasVideo == true }
    /// The chosen output is an audio format, so picture edits (crop, rotate, effects, watermark) don't apply.
    private var outputIsAudio: Bool { item.map { !model.profile(for: $0).isVideo } ?? false }
    private var showPictureEdits: Bool { isVideo && !outputIsAudio }

    var body: some View {
        VStack(spacing: 0) {
            if let item, let info = item.info {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 10) {
                        if let player {
                            if isVideo {
                                PlayerView(player: player.player).frame(minWidth: 480, minHeight: 270)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                HStack(spacing: 14) {
                                    Thumb(item: item, size: 120)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.tags?.title ?? item.name).font(.headline)
                                        Text([item.tags?.artist, item.tags?.album].compactMap { $0 }.joined(separator: " — ")).foregroundStyle(.secondary)
                                        Text(info.formatSummary).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                PlayerView(player: player.player).frame(height: 60)
                            }
                        }
                        if isVideo && outputIsAudio {
                            Label("Output is audio (\(model.profile(for: item).container.displayName)): picture edits don't apply. Trim, volume and audio-track choices do.",
                                  systemImage: "info.circle")
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if showPictureEdits {
                            HStack {
                                Text("Output preview (at the playhead, with your edits and the output size)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                            Group {
                                if let preview {
                                    Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
                                } else {
                                    ProgressView()
                                }
                            }
                            .frame(minWidth: 480, minHeight: 200, maxHeight: 270)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .frame(minWidth: 500)

                    TabView(selection: $tab) {
                        TrimTab(edits: $edits, duration: info.duration, player: player).tabItem { Text("Trim") }.tag("trim")
                        if showPictureEdits {
                            CropTab(edits: $edits, sourceSize: info.videoSize).tabItem { Text("Crop & Rotate") }.tag("crop")
                        }
                        EffectsTab(edits: $edits, isVideo: showPictureEdits).tabItem { Text("Effects") }.tag("effects")
                        if showPictureEdits {
                            WatermarkTab(edits: $edits).tabItem { Text("Watermark") }.tag("watermark")
                        }
                        TracksTab(edits: $edits, info: info, outputIsAudio: outputIsAudio)
                            .tabItem { Text(outputIsAudio ? "Audio Track" : "Audio & Subtitles") }.tag("tracks")
                    }
                    .frame(width: 400)
                }
                .padding(16)
            } else {
                Text("Select a file that has finished loading.").padding(40)
            }
            Divider()
            HStack {
                Button("Reset All") { edits = EditOptions() }
                Spacer()
                if model.selection.count > 1 {
                    Text("Editing \(item?.name ?? ""); applies to \(model.selection.count) selected files")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(model.selection.count > 1 ? "Apply to \(model.selection.count) Files" : "Apply") {
                    for i in model.selectedItems {
                        var e = edits
                        // Trim points and crop are file-specific: only copy them where they fit.
                        if let d = i.info?.duration, let s = e.trimStart, s >= d { e.trimStart = nil }
                        if i.id != item?.id, i.info?.videoSize != item?.info?.videoSize { e.crop = nil }
                        if i.info?.hasVideo != true || !model.profile(for: i).isVideo { e = audioOnly(e) }
                        i.edits = e
                    }
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 960, minHeight: 600)
        .onAppear {
            guard let item else { return }
            edits = item.edits
            player = PlayerModel(url: item.url)
            if let s = item.edits.trimStart { player?.seek(s) }
            refreshPreview()
        }
        .onChange(of: edits) { refreshPreview() }
        .onChange(of: player?.time ?? 0) { old, new in
            if abs(new - old) > 0.5 || player?.player.rate == 0 { refreshPreview() }
        }
    }

    private func audioOnly(_ e: EditOptions) -> EditOptions {
        var o = EditOptions()
        o.trimStart = e.trimStart; o.trimEnd = e.trimEnd; o.volume = e.volume; o.audioTrack = e.audioTrack
        return o
    }

    private func close() {
        player?.tearDown()
        previewTask?.cancel()
        dismiss()
    }

    private func refreshPreview() {
        guard let item, let info = item.info, info.hasVideo, model.profile(for: item).isVideo else { return }
        previewTask?.cancel()
        let e = edits, t = player?.time ?? (edits.trimStart ?? min(10, info.duration / 10))
        let profile = model.profile(for: item).isVideo ? model.profile(for: item) : Profile.builtIn.first { $0.isVideo }!
        let url = item.url, size = info.videoSize
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            if let cg = await PreviewRenderer.outputFrame(url: url, at: t, edits: e, profile: profile, sourceSize: size), !Task.isCancelled {
                preview = NSImage(cgImage: cg, size: .zero)
            }
        }
    }
}

// MARK: - Tabs

struct TrimTab: View {
    @Binding var edits: EditOptions
    let duration: Double
    let player: PlayerModel?

    var body: some View {
        Form {
            Section {
                Toggle("Trim this file", isOn: Binding(get: { edits.hasTrim }, set: { on in
                    if on { edits.trimStart = 0; edits.trimEnd = duration } else { edits.trimStart = nil; edits.trimEnd = nil }
                }))
            }
            if edits.hasTrim {
                Section("Start") {
                    TimeField(value: Binding(get: { edits.trimStart ?? 0 }, set: { edits.trimStart = min(max(0, $0), (edits.trimEnd ?? duration) - 0.1) }))
                    Slider(value: Binding(get: { edits.trimStart ?? 0 }, set: { edits.trimStart = min($0, (edits.trimEnd ?? duration) - 0.1); player?.seek($0) }), in: 0...max(duration, 0.1))
                    Button("Trim From Playhead") { edits.trimStart = min(player?.time ?? 0, (edits.trimEnd ?? duration) - 0.1) }
                }
                Section("End") {
                    TimeField(value: Binding(get: { edits.trimEnd ?? duration }, set: { edits.trimEnd = max(min(duration, $0), (edits.trimStart ?? 0) + 0.1) }))
                    Slider(value: Binding(get: { edits.trimEnd ?? duration }, set: { edits.trimEnd = max($0, (edits.trimStart ?? 0) + 0.1); player?.seek($0) }), in: 0...max(duration, 0.1))
                    Button("Trim To Playhead") { edits.trimEnd = max(player?.time ?? duration, (edits.trimStart ?? 0) + 0.1) }
                }
                Section {
                    LabeledContent("Selected length", value: TimeFormat.precise((edits.trimEnd ?? duration) - (edits.trimStart ?? 0)))
                    Button("Play Selection") {
                        player?.seek(edits.trimStart ?? 0); player?.player.play()
                    }
                }
            } else {
                Text("Play the file and use Trim From / Trim To, or type exact times, to keep only part of it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TimeField: View {
    @Binding var value: Double
    @State private var text = ""
    var body: some View {
        TextField("hh:mm:ss.ms", text: $text)
            .monospacedDigit()
            .onAppear { text = TimeFormat.precise(value) }
            .onChange(of: value) { text = TimeFormat.precise(value) }
            .onSubmit { if let v = TimeFormat.parse(text) { value = v } else { text = TimeFormat.precise(value) } }
    }
}

struct CropTab: View {
    @Binding var edits: EditOptions
    let sourceSize: CGSize
    @State private var keepAspect: String = "free"

    var body: some View {
        Form {
            Section("Rotate & Flip") {
                HStack {
                    Button { edits.rotation = (edits.rotation + 270) % 360 } label: { Label("Left 90°", systemImage: "rotate.left") }
                    Button { edits.rotation = (edits.rotation + 90) % 360 } label: { Label("Right 90°", systemImage: "rotate.right") }
                }
                HStack {
                    Toggle(isOn: $edits.flipHorizontal) { Label("Flip horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    Toggle(isOn: $edits.flipVertical) { Label("Flip vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                }
                LabeledContent("Rotation", value: "\(edits.rotation)°")
            }
            Section("Crop") {
                Toggle("Crop the picture", isOn: Binding(get: { edits.crop != nil }, set: {
                    edits.crop = $0 ? CropRect(left: 0, top: 0, width: sourceSize.width, height: sourceSize.height) : nil
                }))
                if edits.crop != nil {
                    Picker("Keep aspect ratio", selection: $keepAspect) {
                        Text("Free").tag("free"); Text("Original").tag("orig"); Text("16:9").tag("16:9"); Text("4:3").tag("4:3"); Text("1:1").tag("1:1")
                    }
                    .onChange(of: keepAspect) { applyAspect() }
                    cropField("Left", \.left, max: sourceSize.width)
                    cropField("Top", \.top, max: sourceSize.height)
                    cropField("Width", \.width, max: sourceSize.width)
                    cropField("Height", \.height, max: sourceSize.height)
                    Button("Center Crop Area") {
                        guard var c = edits.crop else { return }
                        c.left = ((sourceSize.width - c.width) / 2).rounded(); c.top = ((sourceSize.height - c.height) / 2).rounded()
                        edits.crop = c
                    }
                    Text("Source is \(Int(sourceSize.width))×\(Int(sourceSize.height)) px").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Zoom mode") {
                Picker("When the output aspect differs", selection: Binding(get: { edits.zoomMode ?? .letterbox }, set: { edits.zoomMode = $0 })) {
                    ForEach(ZoomMode.allCases) { Text($0.displayName).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func cropField(_ label: String, _ kp: WritableKeyPath<CropRect, Double>, max: CGFloat) -> some View {
        HStack {
            Text(label).frame(width: 50, alignment: .leading)
            Slider(value: Binding(get: { edits.crop?[keyPath: kp] ?? 0 }, set: { v in
                guard var c = edits.crop else { return }
                c[keyPath: kp] = v.rounded()
                clamp(&c)
                edits.crop = c
                if kp == \.width || kp == \.height { applyAspect(changed: kp) }
            }), in: 0...Double(max))
            TextField("", value: Binding(get: { Int(edits.crop?[keyPath: kp] ?? 0) }, set: { v in
                guard var c = edits.crop else { return }
                c[keyPath: kp] = Double(v); clamp(&c); edits.crop = c
            }), format: .number).frame(width: 60)
        }
    }

    private func clamp(_ c: inout CropRect) {
        c.width = min(max(16, c.width), sourceSize.width)
        c.height = min(max(16, c.height), sourceSize.height)
        c.left = min(max(0, c.left), sourceSize.width - c.width)
        c.top = min(max(0, c.top), sourceSize.height - c.height)
    }

    private func applyAspect(changed: WritableKeyPath<CropRect, Double> = \.width) {
        guard var c = edits.crop else { return }
        let ratio: Double? = switch keepAspect {
        case "orig": sourceSize.width / sourceSize.height
        case "16:9": 16.0 / 9
        case "4:3": 4.0 / 3
        case "1:1": 1
        default: nil
        }
        guard let ratio else { return }
        if changed == \.height { c.width = (c.height * ratio).rounded() } else { c.height = (c.width / ratio).rounded() }
        if c.height > sourceSize.height { c.height = sourceSize.height; c.width = (c.height * ratio).rounded() }
        if c.width > sourceSize.width { c.width = sourceSize.width; c.height = (c.width / ratio).rounded() }
        clamp(&c)
        edits.crop = c
    }
}

struct EffectsTab: View {
    @Binding var edits: EditOptions
    let isVideo: Bool
    var body: some View {
        Form {
            if isVideo {
                Section("Picture") {
                    effect("Brightness", $edits.brightness, -1...1, 0)
                    effect("Contrast", $edits.contrast, 0...2, 1)
                    effect("Saturation", $edits.saturation, 0...2, 1)
                    effect("Hue", $edits.hue, -180...180, 0, unit: "°")
                    Toggle("Deinterlace", isOn: $edits.deinterlace)
                        .help("Smooths combing in interlaced video such as 1080i / 720i")
                }
            }
            Section("Audio") {
                HStack {
                    Text("Volume").frame(width: 80, alignment: .leading)
                    Slider(value: $edits.volume, in: 0...2)
                    Text("\(Int((edits.volume * 100).rounded()))%").monospacedDigit().frame(width: 48)
                    Button("Reset") { edits.volume = 1 }.buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func effect(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ neutral: Double, unit: String = "") -> some View {
        HStack {
            Text(name).frame(width: 80, alignment: .leading)
            Slider(value: v, in: r)
            Text(unit.isEmpty ? String(format: "%.2f", v.wrappedValue) : "\(Int(v.wrappedValue))\(unit)").monospacedDigit().frame(width: 48)
            Button("Reset") { v.wrappedValue = neutral }.buttonStyle(.link)
        }
    }
}

struct WatermarkTab: View {
    @Binding var edits: EditOptions

    var body: some View {
        Form {
            Section {
                Toggle("Add watermark", isOn: Binding(get: { edits.watermark != nil }, set: { edits.watermark = $0 ? Watermark() : nil }))
            }
            if edits.watermark != nil {
                let w = Binding(get: { edits.watermark ?? Watermark() }, set: { edits.watermark = $0 })
                Section {
                    Picker("Type", selection: w.kind) {
                        Text("Text").tag(Watermark.Kind.text); Text("Image").tag(Watermark.Kind.image)
                    }
                    .pickerStyle(.segmented)
                    if w.wrappedValue.kind == .text {
                        TextField("Text", text: w.text)
                        Picker("Font", selection: w.fontName) {
                            ForEach(["Helvetica-Bold", "Helvetica", "Avenir-Heavy", "Futura-Bold", "Georgia-Bold", "Menlo-Bold", "Times-Bold"], id: \.self) {
                                Text($0).tag($0)
                            }
                        }
                        HStack { Text("Size"); Slider(value: w.relativeSize, in: 0.02...0.2) }
                        ColorPicker("Color", selection: Binding(get: {
                            let c = w.wrappedValue.color + [1, 1, 1, 1]
                            return Color(.sRGB, red: c[0], green: c[1], blue: c[2], opacity: c[3])
                        }, set: { col in
                            let ns = NSColor(col).usingColorSpace(.sRGB) ?? .white
                            w.wrappedValue.color = [ns.redComponent, ns.greenComponent, ns.blueComponent, ns.alphaComponent].map(Double.init)
                        }))
                    } else {
                        HStack {
                            Text(w.wrappedValue.imagePath.map { ($0 as NSString).lastPathComponent } ?? "No image chosen")
                                .foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("Choose…") {
                                let p = NSOpenPanel(); p.allowedContentTypes = [.image]
                                if p.runModal() == .OK { w.wrappedValue.imagePath = p.url?.path }
                            }
                        }
                        HStack { Text("Size"); Slider(value: w.imageScale, in: 0.05...0.6) }
                    }
                    Picker("Position", selection: w.position) {
                        ForEach(WatermarkPosition.allCases) { Text($0.displayName).tag($0) }
                    }
                    HStack { Text("Opacity"); Slider(value: w.opacity, in: 0.05...1); Text("\(Int(w.wrappedValue.opacity * 100))%").monospacedDigit() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct TracksTab: View {
    @Binding var edits: EditOptions
    let info: MediaInfo
    var outputIsAudio = false
    var body: some View {
        Form {
            Section("Audio track") {
                if info.audioTracks.isEmpty {
                    Text("This file has no audio.").foregroundStyle(.secondary)
                } else {
                    Picker("Use", selection: Binding(get: { edits.audioTrack ?? 0 }, set: { edits.audioTrack = $0 == 0 ? nil : $0 })) {
                        ForEach(info.audioTracks) { t in Text("Track \(t.index + 1): \(t.summary)").tag(t.index) }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
            if !outputIsAudio {
            Section("Subtitles") {
                if info.subtitleTrackCount == 0 {
                    Text("This file has no subtitle tracks.").foregroundStyle(.secondary)
                } else {
                    Toggle("Keep \(info.subtitleTrackCount) subtitle track(s) in MP4 / MOV / M4V output", isOn: $edits.keepSubtitles)
                    Text("Subtitles are copied as selectable tracks. They are left out when the file is trimmed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            }
        }
        .formStyle(.grouped)
    }
}
