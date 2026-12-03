import SwiftUI
import AVFoundation
import Observation
import ConverterCore

enum ItemStatus: Equatable {
    case loading, ready, queued, converting, done(URL, String), failed(String), skipped, cancelled

    var isFinished: Bool {
        switch self {
        case .done, .failed, .skipped, .cancelled: return true
        default: return false
        }
    }
}

@Observable @MainActor
final class MediaItem: Identifiable {
    let id = UUID()
    let url: URL
    let root: URL?
    /// The .zip, .rar or .7z archive on disk this file was extracted from.
    let archive: URL?
    var info: MediaInfo?
    var tags: Tags?
    var edits = EditOptions()
    /// Per-file output profile; nil uses the main profile.
    var profileID: String?
    var status: ItemStatus = .loading
    var progress: Double = 0
    var thumbnail: NSImage?

    init(url: URL, root: URL?, archive: URL? = nil) { self.url = url; self.root = root; self.archive = archive }

    var name: String { url.lastPathComponent }
    var hasEdits: Bool { edits != EditOptions() }
    var duration: Double {
        guard let d = info?.duration else { return 0 }
        let s = edits.trimStart ?? 0, e = edits.trimEnd ?? d
        return max(0, e - s)
    }
}

@Observable @MainActor
final class AppModel {
    var items: [MediaItem] = []
    var selection: Set<MediaItem.ID> = []
    var profiles: [Profile] = ProfileStore.shared.all()
    var isConverting = false
    var isScanning = false
    var showEditor = false
    var showProfileEditor = false
    var lastSummary: String?
    var compactList = false

    // Persisted preferences
    var profileID: String { didSet { defaults.set(profileID, forKey: "profileID") } }
    var outputFolder: URL? { didSet { defaults.set(outputFolder?.path, forKey: "outputFolder") } }
    var keepFolderStructure: Bool { didSet { defaults.set(keepFolderStructure, forKey: "keepFolderStructure") } }
    var mergeIntoOne = false
    var concurrency: Int { didSet { defaults.set(concurrency, forKey: "concurrency") } }
    var conflictPolicy: ConflictPolicy { didSet { defaults.set(conflictPolicy.rawValue, forKey: "conflictPolicy") } }
    var metadata: MetadataOptions { didSet { if let d = try? JSONEncoder().encode(metadata) { defaults.set(d, forKey: "metadata") } } }
    var revealWhenDone: Bool { didSet { defaults.set(revealWhenDone, forKey: "revealWhenDone") } }
    var playSoundWhenDone: Bool { didSet { defaults.set(playSoundWhenDone, forKey: "playSoundWhenDone") } }
    /// Move each original to the Trash once it has converted (an archive once every file in it has).
    var trashOriginals: Bool { didSet { defaults.set(trashOriginals, forKey: "trashOriginals") } }

    /// A one-off profile edited in Settings without saving it.
    var customProfile: Profile?

    private let defaults = UserDefaults.standard
    private var tasks: [UUID: ConversionTask] = [:]
    private var runner: Task<Void, Never>?
    /// How many files each archive held when it was added. An archive moves to the Trash only when all of them converted.
    private var archiveFileCounts: [URL: Int] = [:]
    /// The Trash setting as it was when Convert was clicked.
    private var trashThisRun = false

    /// The format chosen on first launch: M4A at its highest audio quality, Apple Lossless.
    static let defaultProfileID = "m4a-alac"

    init() {
        profileID = defaults.string(forKey: "profileID") ?? Self.defaultProfileID
        outputFolder = defaults.string(forKey: "outputFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        keepFolderStructure = defaults.object(forKey: "keepFolderStructure") as? Bool ?? true
        concurrency = defaults.object(forKey: "concurrency") as? Int ?? BatchRunner.defaultConcurrency
        conflictPolicy = ConflictPolicy(rawValue: defaults.string(forKey: "conflictPolicy") ?? "") ?? .rename
        metadata = defaults.data(forKey: "metadata").flatMap { try? JSONDecoder().decode(MetadataOptions.self, from: $0) } ?? MetadataOptions()
        revealWhenDone = defaults.object(forKey: "revealWhenDone") as? Bool ?? false
        playSoundWhenDone = defaults.object(forKey: "playSoundWhenDone") as? Bool ?? true
        trashOriginals = defaults.object(forKey: "trashOriginals") as? Bool ?? false
    }

    // MARK: Profiles

    var allProfiles: [Profile] { profiles + (customProfile.map { [$0] } ?? []) }
    var profile: Profile { profile(id: profileID) }

    func profile(id: String) -> Profile {
        allProfiles.first { $0.id == id } ?? Profile.builtIn[0]
    }

    func profile(for item: MediaItem) -> Profile { profile(id: item.profileID ?? profileID) }

    var categories: [String] {
        var seen: [String] = []
        for p in allProfiles where !seen.contains(p.category) { seen.append(p.category) }
        return seen
    }

    func saveUserProfile(_ p: Profile) {
        var p = p
        p.isUserDefined = true
        p.category = "User Defined"
        if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
        ProfileStore.shared.save(profiles)
        profileID = p.id
    }

    func useCustomProfile(_ p: Profile) {
        var p = p
        p.id = "custom"; p.name = "Custom (unsaved)"; p.category = "Custom"; p.isUserDefined = false
        customProfile = p
        profileID = p.id
    }

    func deleteUserProfile(_ p: Profile) {
        profiles.removeAll { $0.id == p.id && $0.isUserDefined }
        ProfileStore.shared.save(profiles)
        if profileID == p.id { profileID = Self.defaultProfileID }
    }

    // MARK: Adding files

    func add(_ urls: [URL]) {
        isScanning = true
        Task.detached(priority: .userInitiated) {
            let found = MediaScanner.collect(urls)
            await MainActor.run {
                let existing = Set(self.items.map { $0.url.standardizedFileURL })
                let fresh = found.filter { !existing.contains($0.url.standardizedFileURL) }
                let new = fresh.map { MediaItem(url: $0.url, root: $0.root, archive: $0.archive) }
                for (item, f) in zip(new, fresh) { if let e = f.error { item.status = .failed(e) } }
                for f in fresh where f.error == nil { if let a = f.archive?.standardizedFileURL { self.archiveFileCounts[a, default: 0] += 1 } }
                self.items.append(contentsOf: new)
                self.isScanning = false
                self.load(new.filter { $0.status == .loading })
            }
        }
    }

    private func load(_ new: [MediaItem]) {
        let opts = metadata
        Task {
            await withTaskGroup(of: Void.self) { group in
                var it = new.makeIterator()
                func next() -> MediaItem? { it.next() }
                for _ in 0..<6 { if let item = next() { group.addTask { await Self.loadOne(item, opts) } } }
                while await group.next() != nil { if let item = next() { group.addTask { await Self.loadOne(item, opts) } } }
            }
        }
    }

    private nonisolated static func loadOne(_ item: MediaItem, _ opts: MetadataOptions) async {
        let url = await item.url
        do {
            let info = try await MediaProbe.probe(url)
            let tags = await TagReader.tags(for: url, options: opts)
            var thumb: NSImage?
            if info.hasVideo, let cg = await PreviewRenderer.sourceFrame(url: url, at: min(10, info.duration / 10), maxSize: 160) {
                thumb = NSImage(cgImage: cg, size: .zero)
            } else if let art = tags.artwork {
                thumb = NSImage(data: art)
            }
            let finalThumb = thumb
            await MainActor.run {
                item.info = info; item.tags = tags; item.thumbnail = finalThumb
                if item.status == .loading { item.status = .ready }
            }
        } catch {
            await MainActor.run { item.status = .failed(error.localizedDescription) }
        }
    }

    func remove(_ ids: Set<MediaItem.ID>) {
        guard !isConverting else { return }
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    func removeAll() { guard !isConverting else { return }; items.removeAll(); selection.removeAll() }

    func move(_ ids: Set<MediaItem.ID>, by offset: Int) {
        guard !isConverting else { return }
        var idx = items.indices.filter { ids.contains(items[$0].id) }
        if offset > 0 { idx.reverse() }
        for i in idx {
            let j = i + offset
            guard items.indices.contains(j), !ids.contains(items[j].id) else { continue }
            items.swapAt(i, j)
        }
    }

    var selectedItems: [MediaItem] { items.filter { selection.contains($0.id) } }

    // MARK: Converting

    func outputURL(for item: MediaItem, profile: Profile) -> URL {
        // A file from an archive is saved next to the archive, in a folder named after it, never in the hidden cache.
        if outputFolder == nil, let archive = item.archive {
            return Converter.outputURL(for: item.url, container: profile.container,
                                       outputFolder: archive.deletingLastPathComponent(), mirrorRoot: item.root)
        }
        return Converter.outputURL(for: item.url, container: profile.container, outputFolder: outputFolder,
                                   mirrorRoot: keepFolderStructure ? item.root : nil)
    }

    func convert() {
        guard !isConverting else { return }
        let ready = items.filter { if case .failed = $0.status, $0.info == nil { return false }; return $0.info != nil }
        guard !ready.isEmpty else { return }
        isConverting = true
        lastSummary = nil
        trashThisRun = trashOriginals
        for item in ready { item.status = .queued; item.progress = 0 }
        let started = Date()

        if mergeIntoOne && ready.count > 1 {
            runner = Task { await runMerge(ready, started: started) }
            return
        }

        let planned = BatchRunner.planOutputs(ready.map { outputURL(for: $0, profile: profile(for: $0)) }, policy: conflictPolicy)
        let jobs = zip(ready, planned).map { item, out -> (MediaItem, ConversionRequest?, ConversionTask) in
            let task = ConversionTask()
            tasks[item.id] = task
            guard let out else { return (item, nil, task) }
            return (item, ConversionRequest(inputs: [item.url], output: out, profile: profile(for: item), edits: item.edits, metadata: metadata), task)
        }
        let trash = trashThisRun
        let limit = concurrency
        runner = Task {
            await BatchRunner.run(jobs.map { JobBox($0, trash: trash) }, concurrency: limit) { box in
                await Self.runOne(box)
            }
            self.finishRun(started: started)
        }
    }

    private struct JobBox: @unchecked Sendable {
        let item: MediaItem, request: ConversionRequest?, task: ConversionTask, trash: Bool
        init(_ t: (MediaItem, ConversionRequest?, ConversionTask), trash: Bool) { item = t.0; request = t.1; task = t.2; self.trash = trash }
    }

    private nonisolated static func runOne(_ box: JobBox) async {
        let item = box.item
        guard let req = box.request else { await MainActor.run { item.status = .skipped }; return }
        if box.task.isCancelled { await MainActor.run { item.status = .cancelled }; return }
        await MainActor.run { item.status = .converting }
        do {
            let r = try await Converter.convert(req, task: box.task) { p in
                Task { @MainActor in item.progress = p }
            }
            var detail = r.detail
            if box.trash, let note = await trashOriginal(item, output: r.output) { detail += " · \(note)" }
            let finalDetail = detail
            await MainActor.run { item.progress = 1; item.status = .done(r.output, finalDetail) }
        } catch MediaError.cancelled {
            await MainActor.run { item.status = .cancelled }
        } catch {
            await MainActor.run { item.status = .failed(error.localizedDescription) }
        }
    }

    private func runMerge(_ ready: [MediaItem], started: Date) async {
        let p = profile
        let first = ready[0]
        let folder = outputFolder ?? first.url.deletingLastPathComponent()
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: ".")
        let out = Converter.uniqueURL(folder.appendingPathComponent("Merged \(stamp).\(p.container.fileExtension)"))
        let task = ConversionTask()
        for item in ready { tasks[item.id] = task; item.status = .converting }
        var edits = first.edits
        edits.trimStart = nil; edits.trimEnd = nil
        let req = ConversionRequest(inputs: ready.map(\.url), output: out, profile: p, edits: edits, metadata: metadata)
        do {
            let r = try await Converter.convert(req, task: task) { prog in
                Task { @MainActor in for item in ready { item.progress = prog } }
            }
            for item in ready {
                var detail = "Merged · \(r.detail)"
                if trashThisRun, let note = await Self.trashOriginal(item, output: r.output) { detail += " · \(note)" }
                item.progress = 1; item.status = .done(r.output, detail)
            }
        } catch MediaError.cancelled {
            for item in ready { item.status = .cancelled }
        } catch {
            for item in ready { item.status = .failed(error.localizedDescription) }
        }
        finishRun(started: started)
    }

    /// Moves a converted file's original to the Trash. Files from an archive are left to `trashArchives`.
    /// Returns a note for the status column when the original was kept.
    private nonisolated static func trashOriginal(_ item: MediaItem, output: URL) async -> String? {
        let (url, archive) = await MainActor.run { (item.url, item.archive) }
        guard archive == nil else { return nil }
        guard url.standardizedFileURL.path != output.standardizedFileURL.path else { return "original kept: it was replaced" }
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); return nil }
        catch { return "original kept: couldn't move it to the Trash" }
    }

    /// Moves each archive to the Trash once every file taken from it has converted.
    private func trashArchives() {
        let groups = Dictionary(grouping: items.filter { $0.archive != nil }) { $0.archive!.standardizedFileURL }
        for (archive, members) in groups {
            guard members.count == archiveFileCounts[archive],
                  members.allSatisfy({ if case .done = $0.status { return true }; return false }) else { continue }
            guard FileManager.default.fileExists(atPath: archive.path) else { continue }
            ArchiveExtractor.removeExtracted(of: archive)
            // Archives nested inside it were extracted to folders of their own.
            let cache = ArchiveExtractor.cacheFolder.standardizedFileURL.path
            for root in Set(members.compactMap(\.root)) where root.standardizedFileURL.path.hasPrefix(cache + "/") {
                try? FileManager.default.removeItem(at: root)
            }
            try? FileManager.default.trashItem(at: archive, resultingItemURL: nil)
            archiveFileCounts[archive] = nil
        }
    }

    private func finishRun(started: Date) {
        if trashThisRun { trashArchives() }
        isConverting = false
        tasks.removeAll()
        runner = nil
        let done = items.filter { if case .done = $0.status { return true }; return false }
        let failed = items.filter { if case .failed = $0.status { return true }; return false }.count
        let skipped = items.filter { $0.status == .skipped }.count
        let secs = Int(Date().timeIntervalSince(started))
        lastSummary = "\(done.count) converted, \(skipped) skipped, \(failed) failed in \(secs / 60) min \(secs % 60) s"
        if playSoundWhenDone { NSSound(named: failed == 0 ? "Glass" : "Basso")?.play() }
        NSApp.requestUserAttention(.informationalRequest)
        if revealWhenDone {
            let urls = done.compactMap { if case .done(let u, _) = $0.status { return u }; return nil }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(Array(Set(urls)).prefix(200).map { $0 }) }
        }
    }

    func stop() {
        for t in tasks.values { t.cancel() }
        runner?.cancel()
        for item in items where item.status == .queued { item.status = .cancelled }
    }

    func resetStatuses() {
        guard !isConverting else { return }
        for item in items where item.status.isFinished && item.info != nil { item.status = .ready; item.progress = 0 }
    }

    var overallProgress: Double {
        let active = items.filter { $0.status != .ready && $0.status != .loading }
        guard !active.isEmpty else { return 0 }
        let weights = active.map { max($0.duration, 1) }
        let total = weights.reduce(0, +)
        let done = zip(active, weights).map { item, w -> Double in
            switch item.status {
            case .done, .failed, .skipped, .cancelled: return w
            default: return w * item.progress
            }
        }.reduce(0, +)
        return done / total
    }
}
