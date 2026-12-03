import SwiftUI
import UniformTypeIdentifiers
import ConverterCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Group {
                if model.items.isEmpty {
                    EmptyStateView(isScanning: model.isScanning)
                } else if model.compactList {
                    CompactList()
                } else {
                    FileTable()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                        .padding(6)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                Task {
                    var urls: [URL] = []
                    for p in providers {
                        if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                           let u = URL(dataRepresentation: url, relativeTo: nil) { urls.append(u) }
                    }
                    await MainActor.run { model.add(urls) }
                }
                return true
            }
            Divider()
            BottomBar()
        }
        .toolbar { MainToolbar() }
        .navigationTitle("Media Converter")
        .navigationSubtitle(subtitle)
        .sheet(isPresented: $model.showEditor) { EditorView() }
        .sheet(isPresented: $model.showProfileEditor) { ProfileEditorView(base: model.profile) }
    }

    private var subtitle: String {
        if model.isScanning { return "Scanning…" }
        if model.items.isEmpty { return "" }
        let total = model.items.reduce(0.0) { $0 + $1.duration }
        let h = Int(total) / 3600, m = Int(total) % 3600 / 60
        return "\(model.items.count) file\(model.items.count == 1 ? "" : "s") · \(h > 0 ? "\(h) h " : "")\(m) min"
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .navigation) {
            Button { FilePanels.addFiles(model) } label: { Label("Add Files", systemImage: "plus") }
                .help("Add audio or video files (⌘O)")
            Button { FilePanels.addFolder(model) } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                .help("Add every audio and video file in a folder (and any .zip, .rar or .7z inside it)")
        }
        ToolbarItemGroup {
            Button { model.showEditor = true } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                .help("Trim, crop, rotate, effects, watermark, audio track and subtitles for the selected files")
                .disabled(model.selection.isEmpty || model.isConverting)
            Button { model.move(model.selection, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                .disabled(model.selection.isEmpty || model.isConverting)
            Button { model.move(model.selection, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                .disabled(model.selection.isEmpty || model.isConverting)
            Button { model.remove(model.selection) } label: { Label("Remove", systemImage: "minus.circle") }
                .disabled(model.selection.isEmpty || model.isConverting)
            Button { model.removeAll() } label: { Label("Clear", systemImage: "trash") }
                .disabled(model.items.isEmpty || model.isConverting)
            Picker("View", selection: $model.compactList) {
                Label("Report", systemImage: "list.bullet.rectangle").tag(false)
                Label("List", systemImage: "list.bullet").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Switch between the detailed report view and a compact list")
        }
    }
}

/// Shown while the list is empty: numbered steps that show each control's own icon, with working buttons
/// for adding files, and the drop zone around them.
struct EmptyStateView: View {
    let isScanning: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if isScanning {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Scanning for media…").foregroundStyle(.secondary)
                }
            } else {
                guide
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Getting Started").font(.largeTitle.bold())
            Divider()
            step(1) {
                Text("Click")
                Button { FilePanels.addFiles(model) } label: { Label("Add Files", systemImage: "plus") }
                Text("or")
                Button { FilePanels.addFolder(model) } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                Text("to choose what to convert.")
            }
            Label("Or drop files, folders or .zip, .rar or .7z archives anywhere in this window.", systemImage: "arrow.down.doc")
                .foregroundStyle(.secondary)
                .padding(.leading, 34)
            step(2) {
                Text("Optional: select a file and click")
                icon("slider.horizontal.3")
                Text("to trim, crop, rotate, add effects or a watermark.")
            }
            step(3) {
                Text("Pick an output format from")
                chip("Format")
                Text("and where to save from")
                chip("Save to")
                Text("at the bottom.")
            }
            step(4) {
                Text("Click")
                chip("Convert", systemImage: "arrow.triangle.2.circlepath")
                Text("to convert.")
            }
            Divider()
            Text("Reads MP3 · FLAC · M4A · AAC · ALAC · WAV · AIFF · CAF · AC-3 · MP4 · MOV · M4V · 3GP · MTS/M2TS")
                .font(.callout).foregroundStyle(.secondary)
        }
        .font(.title3)
        .padding(32)
        .frame(maxWidth: 760)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
    }

    private func step<Content: View>(_ n: Int, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text("\(n).").monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            HStack(spacing: 8) { content() }.fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A toolbar icon as it appears in the window, so the step points at the right control.
    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
    }

    /// The name of a control further down the window, drawn like a key cap.
    private func chip(_ title: String, systemImage: String? = nil) -> some View {
        Group {
            if let systemImage { Label(title, systemImage: systemImage) } else { Text(title) }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.5)))
    }
}

// MARK: - Report view

struct FileTable: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Table(model.items, selection: $model.selection) {
            TableColumn("File") { item in
                HStack(spacing: 8) {
                    Thumb(item: item, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.tags?.title ?? item.name).lineLimit(1)
                        Text(subtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .help(item.url.path)
            }
            .width(min: 220, ideal: 340)
            TableColumn("Duration") { item in
                HStack(spacing: 3) {
                    Text(TimeFormat.short(item.duration)).monospacedDigit()
                    if item.edits.hasTrim { Image(systemName: "scissors").font(.caption2).foregroundStyle(.secondary) }
                    if item.hasEdits && (item.edits.hasVideoEdits || item.edits.volume != 1) {
                        Image(systemName: "wand.and.stars").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .width(70)
            TableColumn("Source") { item in
                Text(item.info?.formatSummary ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .width(min: 140, ideal: 230)
            TableColumn("Output") { item in
                ProfileMenu(model: model, selection: Binding(get: { item.profileID ?? model.profileID },
                                               set: { item.profileID = $0 == model.profileID ? nil : $0 }),
                            compact: true)
                    .disabled(model.isConverting)
            }
            .width(min: 120, ideal: 190)
            TableColumn("Status") { item in StatusView(item: item) }
                .width(min: 120, ideal: 200)
        }
        .contextMenu(forSelectionType: MediaItem.ID.self) { ids in
            RowMenu(model: model, ids: ids)
        } primaryAction: { ids in
            model.selection = ids
            model.showEditor = true
        }
    }

    private func subtitle(_ item: MediaItem) -> String {
        guard let t = item.tags else { return item.name }
        let parts = [t.artist, t.album].compactMap { $0 }
        return parts.isEmpty ? item.name : parts.joined(separator: " — ")
    }
}

// MARK: - Compact list view

struct CompactList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        List(model.items, selection: $model.selection) { item in
            HStack {
                Thumb(item: item, size: 18)
                Text(item.name).lineLimit(1)
                Spacer()
                Text(TimeFormat.short(item.duration)).monospacedDigit().foregroundStyle(.secondary)
                StatusView(item: item).frame(width: 150, alignment: .trailing)
            }
        }
        .contextMenu(forSelectionType: MediaItem.ID.self) { ids in RowMenu(model: model, ids: ids) } primaryAction: { ids in
            model.selection = ids; model.showEditor = true
        }
    }
}

/// Takes the model directly: menus and table cells are built outside the window's environment on macOS.
struct RowMenu: View {
    let model: AppModel
    let ids: Set<MediaItem.ID>
    var body: some View {
        let items = model.items.filter { ids.contains($0.id) }
        Button("Edit…") { model.selection = ids; model.showEditor = true }
        Menu("Output Format") {
            Button("Use Main Format") { items.forEach { $0.profileID = nil } }
            Divider()
            ForEach(model.categories, id: \.self) { cat in
                Section(cat) {
                    ForEach(model.allProfiles.filter { $0.category == cat }) { p in
                        Button(p.name) { items.forEach { $0.profileID = p.id } }
                    }
                }
            }
        }
        Button("Reset Edits") { items.forEach { $0.edits = EditOptions() } }
        Divider()
        Button("Show Source in Finder") { NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url)) }
        let outputs = items.compactMap { if case .done(let u, _) = $0.status { return u }; return nil }
        Button("Show Output in Finder") { NSWorkspace.shared.activateFileViewerSelecting(outputs) }.disabled(outputs.isEmpty)
        Button("Play Output") { outputs.first.map { _ = NSWorkspace.shared.open($0) } }.disabled(outputs.isEmpty)
        Divider()
        Button("Remove", role: .destructive) { model.remove(ids) }.disabled(model.isConverting)
    }
}

struct Thumb: View {
    let item: MediaItem
    let size: CGFloat
    var body: some View {
        Group {
            if let t = item.thumbnail {
                Image(nsImage: t).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: item.info?.hasVideo == true ? "film" : "music.note")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size * (item.info?.hasVideo == true ? 16 / 9 : 1), height: size)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

struct StatusView: View {
    let item: MediaItem
    var body: some View {
        switch item.status {
        case .loading:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Reading…").foregroundStyle(.secondary) }
        case .ready:
            Text("Ready").foregroundStyle(.secondary)
        case .queued:
            Label("Waiting", systemImage: "clock").foregroundStyle(.secondary)
        case .converting:
            HStack(spacing: 6) {
                ProgressView(value: item.progress).frame(minWidth: 60)
                Text("\(Int(item.progress * 100))%").monospacedDigit().font(.caption)
            }
        case .done(let url, let detail):
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Label(detail, systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.plain).foregroundStyle(.green).lineLimit(1)
            .help("\(url.path)\nClick to show in Finder")
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(2).help(msg)
        case .skipped:
            Label("Skipped (output exists)", systemImage: "arrow.uturn.right").foregroundStyle(.secondary)
        case .cancelled:
            Label("Stopped", systemImage: "stop.circle").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Bottom bar

struct BottomBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Format").frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
                ProfileMenu(model: model, selection: $model.profileID, compact: false).frame(maxWidth: 360)
                Button("Settings…") { model.showProfileEditor = true }
                    .help("Encoder, bitrate, sample rate, channels, resolution, frame rate… Save as your own profile.")
                Text(profileSummary(model.profile)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
            HStack(spacing: 10) {
                Text("Save to").frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
                Menu {
                    Button("Same Folder as Source") { model.outputFolder = nil }
                    Button("Choose Folder…") { FilePanels.chooseOutput(model) }
                    if let f = model.outputFolder {
                        Divider()
                        Button("Open in Finder") { NSWorkspace.shared.open(f) }
                    }
                } label: {
                    Label(model.outputFolder?.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "Same folder as each source file",
                          systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 420)
                Toggle("Keep folder structure", isOn: $model.keepFolderStructure)
                    .disabled(model.outputFolder == nil)
                    .help("Recreate the sub-folders of added folders inside the output folder")
                Toggle("Merge into one file", isOn: $model.mergeIntoOne)
                    .help("Join all files, in list order, into a single output file")
                Toggle("Move originals to Trash", isOn: $model.trashOriginals)
                    .disabled(model.isConverting)
                    .help("After a file converts successfully, move the original to the Trash. Files that fail, are skipped or are stopped are kept. An archive moves to the Trash once every file in it has converted.")
                Spacer()
            }
            HStack {
                if model.isConverting {
                    ProgressView(value: model.overallProgress).frame(maxWidth: 360)
                    Text("\(Int(model.overallProgress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                } else if let s = model.lastSummary {
                    Label(s, systemImage: "checkmark.seal").foregroundStyle(.secondary)
                    Button("Reset") { model.resetStatuses() }.buttonStyle(.link)
                }
                Spacer()
                if model.isConverting {
                    Button(role: .cancel) { model.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(minWidth: 90) }
                        .controlSize(.large)
                } else {
                    Button { model.convert() } label: { Label("Convert", systemImage: "arrow.triangle.2.circlepath").frame(minWidth: 110) }
                        .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.items.allSatisfy { $0.info == nil })
                }
            }
        }
        .padding(12)
        .background(.bar)
    }
}

func profileSummary(_ p: Profile) -> String {
    var parts: [String] = [p.container.displayName]
    if let v = p.video {
        parts.append(v.codec.displayName)
        if let w = v.width, let h = v.height { parts.append("\(w)×\(h)") }
        if let f = v.frameRate { parts.append(String(format: "%g fps", f)) }
        if let b = v.bitrate { parts.append("\(b / 1000) kbps video") }
    }
    let a = p.audio
    parts.append(a.codec == .matchSource ? "audio matches source" : a.codec.displayName)
    if let b = a.bitrate, a.codec.usesBitrate { parts.append("\(b / 1000) kbps") }
    if let r = a.sampleRate { parts.append(String(format: "%g kHz", r / 1000)) }
    if let c = a.channels { parts.append(c == 1 ? "mono" : "stereo") }
    if let d = a.bitDepth, a.codec.usesBitDepth { parts.append("\(d)-bit") }
    return parts.joined(separator: " · ")
}

/// Takes the model directly: table cells built off screen can't read it from the environment on macOS.
struct ProfileMenu: View {
    let model: AppModel
    @Binding var selection: String
    let compact: Bool
    var body: some View {
        Picker(compact ? "" : "Format", selection: $selection) {
            ForEach(model.categories, id: \.self) { cat in
                Section(cat) {
                    ForEach(model.allProfiles.filter { $0.category == cat }) { p in
                        Text(p.name).tag(p.id)
                    }
                }
            }
        }
        .labelsHidden()
    }
}

enum TimeFormat {
    static func short(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "–" }
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func precise(_ s: Double) -> String {
        let t = max(0, s)
        let ms = Int((t - t.rounded(.down)) * 1000)
        let i = Int(t)
        return String(format: "%02d:%02d:%02d.%03d", i / 3600, i % 3600 / 60, i % 60, ms)
    }
    static func parse(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }
}

@MainActor
enum FilePanels {
    static func addFiles(_ model: AppModel) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.audio, .movie, .audiovisualContent, .zip, .folder]
            + ["rar", "7z"].compactMap { UTType(filenameExtension: $0) }
        p.message = "Choose audio or video files, folders, or .zip, .rar or .7z archives"
        if p.runModal() == .OK { model.add(p.urls) }
    }

    static func addFolder(_ model: AppModel) {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.message = "Every audio and video file inside (including sub-folders and .zip, .rar and .7z archives) will be added"
        if p.runModal() == .OK { model.add(p.urls) }
    }

    static func chooseOutput(_ model: AppModel) {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Save Here"
        if p.runModal() == .OK, let u = p.url { model.outputFolder = u }
    }
}
