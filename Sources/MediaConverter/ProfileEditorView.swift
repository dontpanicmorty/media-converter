import SwiftUI
import ConverterCore

struct ProfileEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Profile
    @State private var saveName = ""
    @State private var askingName = false
    @State private var resolutionText = ""

    init(base: Profile) {
        _draft = State(initialValue: base)
        _resolutionText = State(initialValue: base.video.flatMap { v in v.width.flatMap { w in v.height.map { "\(w)×\($0)" } } } ?? "")
    }

    private let bitrates = [32, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 288, 320]
    private let rates: [Double] = [8000, 11025, 16000, 22050, 32000, 44100, 48000, 88200, 96000, 176400, 192000]
    private let resolutions = ["3840×2160", "2560×1440", "1920×1080", "1280×720", "1024×576", "854×480", "640×360", "720×480", "720×576", "640×480", "1080×1920"]
    private let frameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Profile") {
                    Picker("Start from", selection: Binding(get: { draft.id }, set: { id in
                        draft = model.profile(id: id)
                        resolutionText = draft.video.flatMap { v in v.width.flatMap { w in v.height.map { "\(w)×\($0)" } } } ?? ""
                    })) {
                        ForEach(model.categories, id: \.self) { cat in
                            Section(cat) { ForEach(model.allProfiles.filter { $0.category == cat }) { Text($0.name).tag($0.id) } }
                        }
                    }
                    Picker("Container", selection: Binding(get: { draft.container }, set: setContainer)) {
                        Section("Audio") { ForEach(Container.allCases.filter { !$0.isVideo }) { Text($0.displayName).tag($0) } }
                        Section("Video") { ForEach(Container.allCases.filter(\.isVideo)) { Text($0.displayName).tag($0) } }
                    }
                }

                if draft.container.isVideo {
                    let v = Binding(get: { draft.video ?? VideoSettings(codec: .h264) }, set: { draft.video = $0 })
                    Section("Video") {
                        Picker("Encoder", selection: v.codec) {
                            ForEach(draft.container.allowedVideoCodecs) { Text($0.displayName).tag($0) }
                        }
                        HStack {
                            Picker("Resolution", selection: Binding(get: { resolutionText.isEmpty ? "source" : (resolutions.contains(resolutionText) ? resolutionText : "custom") },
                                                                     set: { sel in
                                if sel == "source" { resolutionText = ""; v.wrappedValue.width = nil; v.wrappedValue.height = nil }
                                else if sel != "custom" { resolutionText = sel; applyResolution(v) }
                            })) {
                                Text("Same as source").tag("source")
                                ForEach(resolutions, id: \.self) { Text($0).tag($0) }
                                Text("Custom").tag("custom")
                            }
                            TextField("W×H", text: $resolutionText).frame(width: 110)
                                .onSubmit { applyResolution(v) }
                                .help("Type your own size as 1280×720 or 1280*720")
                        }
                        Picker("Aspect ratio", selection: v.aspectRatio) {
                            Text("Keep original").tag(Double?.none)
                            Text("16:9").tag(Optional(16.0 / 9)); Text("4:3").tag(Optional(4.0 / 3))
                            Text("1:1").tag(Optional(1.0)); Text("9:16").tag(Optional(9.0 / 16)); Text("21:9").tag(Optional(21.0 / 9))
                        }
                        Picker("Zoom mode", selection: v.zoomMode) { ForEach(ZoomMode.allCases) { Text($0.displayName).tag($0) } }
                        Picker("Frame rate", selection: v.frameRate) {
                            Text("Same as source").tag(Double?.none)
                            ForEach(frameRates, id: \.self) { Text(String(format: "%g fps", $0)).tag(Optional($0)) }
                        }
                        if v.wrappedValue.codec.usesBitrate {
                            Picker("Video bitrate", selection: v.bitrate) {
                                Text("Automatic").tag(Int?.none)
                                ForEach([600, 1000, 1500, 2000, 3000, 4000, 5000, 6000, 8000, 10000, 12000, 16000, 20000, 30000, 40000], id: \.self) {
                                    Text($0 >= 1000 ? String(format: "%g Mbps", Double($0) / 1000) : "\($0) kbps").tag(Optional($0 * 1000))
                                }
                            }
                        }
                    }
                }

                Section("Audio") {
                    Picker("Encoder", selection: $draft.audio.codec) {
                        ForEach(draft.container.allowedAudioCodecs) { Text($0.displayName).tag($0) }
                    }
                    if draft.audio.codec.usesBitrate {
                        Picker("Bitrate", selection: $draft.audio.bitrate) {
                            Text("Automatic").tag(Int?.none)
                            ForEach(bitrates, id: \.self) { Text("\($0) kbps").tag(Optional($0 * 1000)) }
                        }
                    }
                    Picker("Sample rate", selection: $draft.audio.sampleRate) {
                        Text("Same as source").tag(Double?.none)
                        ForEach(rates.filter { draft.audio.codec.isLossless || $0 <= 48000 }, id: \.self) {
                            Text(String(format: "%g kHz", $0 / 1000)).tag(Optional($0))
                        }
                    }
                    Picker("Channels", selection: $draft.audio.channels) {
                        Text("Same as source").tag(Int?.none); Text("Mono").tag(Optional(1)); Text("Stereo").tag(Optional(2))
                    }
                    if draft.audio.codec.usesBitDepth {
                        Picker("Bit depth", selection: $draft.audio.bitDepth) {
                            Text("Same as source").tag(Int?.none)
                            Text("16-bit").tag(Optional(16)); Text("24-bit").tag(Optional(24))
                            if draft.audio.codec == .pcm { Text("32-bit float").tag(Optional(32)) }
                        }
                    }
                    if draft.audio.codec == .matchSource {
                        Text("Lossless sources (FLAC, WAV, AIFF, ALAC) become Apple Lossless; lossy sources (MP3, AAC…) become AAC. AAC audio already in an MP4/M4A is copied without re-encoding.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text(profileSummary(draft)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if draft.isUserDefined {
                    Button("Delete Profile", role: .destructive) { model.deleteUserProfile(draft); dismiss() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save as…") { saveName = draft.isUserDefined ? draft.name : "My \(draft.container.displayName) profile"; askingName = true }
                Button("Use") {
                    if draft == model.profile(id: draft.id) { model.profileID = draft.id } else { model.useCustomProfile(draft) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 640)
        .alert("Save Profile", isPresented: $askingName) {
            TextField("Name", text: $saveName)
            Button("Save") {
                var p = draft
                if !p.isUserDefined || p.name != saveName { p.id = "user-\(UUID().uuidString.prefix(8))" }
                p.name = saveName.isEmpty ? "Untitled" : saveName
                model.saveUserProfile(p)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saved profiles appear under User Defined.") }
    }

    private func setContainer(_ c: Container) {
        draft.container = c
        if !c.allowedAudioCodecs.contains(draft.audio.codec) { draft.audio.codec = c.allowedAudioCodecs[0] }
        if c.isVideo {
            if draft.video == nil { draft.video = VideoSettings(codec: .h264) }
            if let v = draft.video, !c.allowedVideoCodecs.contains(v.codec) { draft.video?.codec = c.allowedVideoCodecs[0] }
        } else {
            draft.video = nil
        }
    }

    private func applyResolution(_ v: Binding<VideoSettings>) {
        let parts = resolutionText.lowercased().split(whereSeparator: { "x×* ".contains($0) }).compactMap { Int($0) }
        if parts.count == 2, parts[0] >= 16, parts[1] >= 16 {
            v.wrappedValue.width = parts[0] & ~1; v.wrappedValue.height = parts[1] & ~1
        }
    }
}

struct PreferencesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Conversion") {
                Stepper("Convert \(model.concurrency) file\(model.concurrency == 1 ? "" : "s") at once", value: $model.concurrency, in: 1...16)
                Picker("If the output file exists", selection: $model.conflictPolicy) {
                    ForEach(ConflictPolicy.allCases) { Text($0.displayName).tag($0) }
                }
            }
            Section("Tags & artwork") {
                Toggle("Copy tags (title, artist, album, track…)", isOn: $model.metadata.copyTags)
                Toggle("Embed cover art", isOn: $model.metadata.embedArtwork)
                Toggle("Use cover image from the same folder when a file has none", isOn: $model.metadata.useFolderArtwork)
                    .disabled(!model.metadata.embedArtwork)
                Toggle("Fill missing title / track number from the file name", isOn: $model.metadata.fillFromFileName)
            }
            Section("When finished") {
                Toggle("Play a sound", isOn: $model.playSoundWhenDone)
                Toggle("Show converted files in Finder", isOn: $model.revealWhenDone)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
