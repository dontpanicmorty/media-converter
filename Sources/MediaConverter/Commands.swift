import SwiftUI
import ConverterCore

/// Menu bar: File, Edit, View, Tools, Window and Help.
struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // File
        CommandGroup(replacing: .newItem) {
            Button("Add Files…") { FilePanels.addFiles(model) }.keyboardShortcut("o")
            Button("Add Folder…") { FilePanels.addFolder(model) }.keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Choose Output Folder…") { FilePanels.chooseOutput(model) }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Save Next to Source Files") { model.outputFolder = nil }.disabled(model.outputFolder == nil)
            Button("Open Output Folder") { model.outputFolder.map { _ = NSWorkspace.shared.open($0) } }
                .disabled(model.outputFolder == nil)
            Button("Show Converted Files in Finder") {
                let urls = model.items.compactMap { if case .done(let u, _) = $0.status { return u }; return nil }
                NSWorkspace.shared.activateFileViewerSelecting(Array(urls.prefix(200)))
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!model.items.contains { if case .done = $0.status { return true }; return false })
        }

        // Edit (the system Undo / Cut / Copy / Paste / Select All stay above these)
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Edit Selected File…") { model.showEditor = true }
                .keyboardShortcut("e")
                .disabled(model.selection.isEmpty || model.isConverting)
            Button("Reset Edits on Selected Files") { model.selectedItems.forEach { $0.edits = EditOptions() } }
                .disabled(model.selection.isEmpty || model.isConverting)
            Divider()
            Button("Select All Files") { model.selection = Set(model.items.map(\.id)) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.items.isEmpty)
            Button("Move Selected Up") { model.move(model.selection, by: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(model.selection.isEmpty || model.isConverting)
            Button("Move Selected Down") { model.move(model.selection, by: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(model.selection.isEmpty || model.isConverting)
            Button("Remove Selected Files") { model.remove(model.selection) }
                .keyboardShortcut(.delete)
                .disabled(model.selection.isEmpty || model.isConverting)
            Button("Clear List") { model.removeAll() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.items.isEmpty || model.isConverting)
        }

        // View
        CommandGroup(before: .toolbar) {
            Button("Report View") { model.compactList = false }.keyboardShortcut("1")
            Button("List View") { model.compactList = true }.keyboardShortcut("2")
            Divider()
        }

        // Tools
        CommandMenu("Tools") {
            Button("Convert") { model.convert() }
                .keyboardShortcut(.return)
                .disabled(model.isConverting || model.items.allSatisfy { $0.info == nil })
            Button("Stop") { model.stop() }
                .keyboardShortcut(".")
                .disabled(!model.isConverting)
            Button("Reset Finished Files") { model.resetStatuses() }
                .disabled(model.isConverting)
            Divider()
            Button("Profile Settings…") { model.showProfileEditor = true }
                .keyboardShortcut(",", modifiers: [.command, .option])
            Toggle("Merge into One File", isOn: Binding(get: { model.mergeIntoOne }, set: { model.mergeIntoOne = $0 }))
            Toggle("Keep Folder Structure", isOn: Binding(get: { model.keepFolderStructure }, set: { model.keepFolderStructure = $0 }))
            Divider()
            Button("Copy Command-Line Tool Path") {
                let path = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/mediaconvert").path
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\"\(path)\"", forType: .string)
            }
            Button("Clear Extracted Archive Cache") {
                let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                try? FileManager.default.removeItem(at: ArchiveExtractor.cacheFolder)
                try? FileManager.default.removeItem(at: caches.appendingPathComponent("Media Converter/Unzipped"))  // older versions
            }
            .disabled(model.isConverting)
        }

        // Help
        CommandGroup(replacing: .help) {
            Button("Media Converter Help") { openWindow(id: "help") }.keyboardShortcut("?")
            Button("Supported Formats") { openWindow(id: "help") }
        }
    }
}

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Media Converter").font(.largeTitle.bold())
                Text("Convert audio and video natively on Apple Silicon.").foregroundStyle(.secondary)

                section("Quick start", [
                    "Add files with File ▸ Add Files… (⌘O), Add Folder… (⇧⌘O), or drag files, folders or .zip, .rar or .7z archives into the window.",
                    "Pick a format at the bottom of the window. The recommended default, “M4A – Apple Lossless (ALAC)”, keeps full quality.",
                    "Choose where to save, or keep the converted files next to the originals.",
                    "Click Convert (⌘↩). Stop with ⌘. at any time.",
                ])
                section("Editing (Edit ▸ Edit Selected File…, ⌘E)", [
                    "Trim: type exact times or use Trim From / Trim To at the playhead.",
                    "Crop & Rotate: crop area, keep aspect ratio, zoom mode, rotate 90°, flip.",
                    "Effects: brightness, contrast, saturation, hue, volume and deinterlace, with a live preview.",
                    "Watermark: text or image, position and opacity.",
                    "Audio & Subtitles: choose the audio track and keep subtitle tracks.",
                    "Select several files before editing to apply the same edits to all of them.",
                ])
                section("Profiles (Tools ▸ Profile Settings…, ⌥⌘,)", [
                    "Change encoder, bitrate, sample rate, channels, bit depth, resolution, aspect ratio, frame rate and video bitrate.",
                    "Save as… stores the settings under User Defined so you can reuse them later.",
                    "Pick a different output format for one file from its Output column or the right-click menu.",
                ])
                section("Supported formats", [
                    "Reads: MP3, FLAC, M4A/AAC, ALAC, WAV, AIFF, CAF, AC-3, AMR, MP4, MOV, M4V, 3GP, MTS/M2TS/TS.",
                    "Writes audio: M4A (AAC, HE-AAC, Apple Lossless), M4B, M4R, AAC, FLAC, WAV, AIFF, CAF (incl. Opus).",
                    "Writes video: MP4 and M4V (H.264, HEVC), MOV (H.264, HEVC, ProRes).",
                    "Not available: MP3, OGG, WMA output and MKV, AVI, WMV, FLV, WebM input. macOS has no encoder or decoder for these.",
                ])
                section("Tips", [
                    "Lossless sources (FLAC, WAV) become Apple Lossless with “Match source”, so nothing is lost.",
                    "AAC audio inside MP4 videos is copied without re-encoding when extracting audio.",
                    "Cover art next to the files (cover.jpg, folder.jpg, *front*.jpg) is embedded automatically.",
                    "The command-line tool `mediaconvert` is inside the app. Copy its path from the Tools menu.",
                ])
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.bold())
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•")
                    Text(.init(line)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
