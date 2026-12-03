import Foundation

public enum ConflictPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case rename, overwrite, skip
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .rename: return "Keep both (add a number)"
        case .overwrite: return "Replace existing file"
        case .skip: return "Skip the file"
        }
    }
}

/// A media file found when adding files, folders or archives.
public struct FoundMedia: Sendable, Hashable {
    public var url: URL
    /// The folder (or extracted archive) it was added from; used to mirror the folder layout in the output.
    public var root: URL?
    /// The archive (.zip, .rar or .7z) on disk that the file was extracted from, if any.
    public var archive: URL?
    /// Set when an archive couldn't be opened; `url` is then the archive itself.
    public var error: String?

    public init(url: URL, root: URL?, archive: URL? = nil, error: String? = nil) {
        self.url = url; self.root = root; self.archive = archive; self.error = error
    }
}

public enum MediaScanner {
    /// Expands folders recursively and extracts archives, returning the media files inside in name order.
    /// An archive that can't be opened comes back as one entry with `error` set.
    public static func collect(_ urls: [URL]) -> [FoundMedia] {
        var found: [FoundMedia] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                found += scanFolder(url, root: url.deletingLastPathComponent(), archive: nil, depth: 0)
            } else if ArchiveExtractor.isArchive(url) {
                found += open(url, archive: url, depth: 0)
            } else if MediaProbe.isMedia(url) {
                found.append(FoundMedia(url: url, root: nil))
            }
        }
        return found
    }

    /// Archives inside archives are opened too, down to this depth.
    static let maxArchiveDepth = 3

    /// `archive` is the archive on disk the files belong to: the one itself, or the outer one when nested.
    static func open(_ url: URL, archive: URL, depth: Int) -> [FoundMedia] {
        guard depth < maxArchiveDepth else { return [] }
        do {
            let root = try ArchiveExtractor.extract(url)
            return scanFolder(root, root: root, archive: archive, depth: depth + 1)
        } catch {
            return [FoundMedia(url: url, root: nil, archive: archive, error: error.localizedDescription)]
        }
    }

    static func scanFolder(_ dir: URL, root: URL, archive: URL?, depth: Int) -> [FoundMedia] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [FoundMedia] = []
        var archives: [URL] = []
        for case let u as URL in e {
            if u.lastPathComponent == "__MACOSX" { e.skipDescendants(); continue }
            if ArchiveExtractor.isArchive(u) { archives.append(u) }
            else if MediaProbe.isMedia(u) { files.append(FoundMedia(url: u, root: root, archive: archive)) }
        }
        for a in archives {
            // An archive found in a folder on disk is its own source; one found inside an archive belongs to the outer one.
            files += open(a, archive: archive ?? a, depth: depth)
        }
        return files.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }
}

/// Opens .zip, .rar and .7z archives with 7-Zip's command-line program (`7zz`), the engine PeaZip uses for these
/// formats. The app bundles it in Contents/Helpers; it is free, open source and runs offline.
public enum ArchiveExtractor {
    public static let extensions: Set<String> = ["zip", "rar", "7z"]

    /// True for an archive to open. The later parts of a split RAR ("name.part2.rar") are skipped: 7-Zip reads them
    /// when it opens the first part.
    public static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard extensions.contains(url.pathExtension.lowercased()) else { return false }
        if name.hasSuffix(".rar"), let r = name.range(of: #"\.part0*([0-9]+)\.rar$"#, options: .regularExpression) {
            let n = Int(name[r].filter(\.isNumber)) ?? 1
            return n == 1
        }
        return true
    }

    /// Where extracted archives are kept, one folder per archive, until cleared from the Tools menu.
    public static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Media Converter/Extracted", isDirectory: true)
    }

    /// The bundled `7zz`: MC_7ZZ if set, then the app's Contents/Helpers (also found from the command-line tool
    /// inside the app), then `7zz` on the PATH.
    public static func sevenZip() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["MC_7ZZ"] { candidates.append(URL(fileURLWithPath: env)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz"))
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        candidates.append(exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/7zz"))
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("7zz"))
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// Extracts an archive and returns the folder holding it: `<folder>/<archive name>/…`. The same archive (same
    /// path, size and date) is extracted once and reused.
    public static func extract(_ archive: URL) throws -> URL {
        let fm = FileManager.default
        guard let tool = sevenZip() else {
            throw MediaError.failed("Can't open \(archive.lastPathComponent): 7-Zip (7zz) is missing from the app.")
        }
        let root = extractionRoot(for: archive)
        let base = archive.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #"\.part0*1$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let dest = root.appendingPathComponent(base, isDirectory: true)
        let done = root.appendingPathComponent(".complete")
        if fm.fileExists(atPath: done.path) { return root }
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = tool
        // x: extract with folders · -y: answer yes · -bso0/-bsp0: quiet · -o: destination. Standard input is empty, so a
        // password-protected archive fails instead of waiting for a password.
        p.arguments = ["x", "-y", "-bso0", "-bsp0", "-o" + dest.path, "--", archive.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        p.standardError = errPipe
        try p.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        // 0: success · 1: warnings (some files not extracted) · 2 and up: failure
        guard p.terminationStatus <= 1 else {
            try? fm.removeItem(at: root)
            throw MediaError.failed(reason(String(decoding: errData, as: UTF8.self), archive: archive))
        }
        try? fm.removeItem(at: dest.appendingPathComponent("__MACOSX"))
        fm.createFile(atPath: done.path, contents: nil)
        return root
    }

    /// The cache folder for one archive, named after a hash of its path, size and date (FNV-1a).
    static func extractionRoot(for archive: URL) -> URL {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: archive.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var hash: UInt64 = 1469598103934665603
        for byte in "\(archive.standardizedFileURL.path)|\(size)|\(date)".utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return cacheFolder.appendingPathComponent(String(hash, radix: 16), isDirectory: true)
    }

    /// Deletes an archive's extracted copy. Call it before the archive itself moves (its path is part of the key).
    public static func removeExtracted(of archive: URL) {
        try? FileManager.default.removeItem(at: extractionRoot(for: archive))
    }

    static func reason(_ stderr: String, archive: URL) -> String {
        let name = archive.lastPathComponent, e = stderr.lowercased()
        if e.contains("password") || e.contains("encrypted") { return "\(name) is password-protected, which isn't supported." }
        if e.contains("missing volume") || e.contains("unexpected end") || e.contains("there are some data after the end") {
            return "\(name) is incomplete: a part of the archive is missing or damaged."
        }
        if e.contains("can not open the file as archive") || e.contains("cannot open the file as archive") {
            return "\(name) isn't a readable .zip, .rar or .7z archive."
        }
        let line = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("ERROR") || $0.hasPrefix("Error") } ?? ""
        return "Couldn't open \(name)" + (line.isEmpty ? "." : ": \(line)")
    }
}

/// Runs many conversions with a concurrency limit.
public enum BatchRunner {
    public static var defaultConcurrency: Int {
        max(1, min(8, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    /// Resolves where a request should write given the conflict policy; nil means skip.
    public static func resolve(_ url: URL, policy: ConflictPolicy) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        switch policy {
        case .overwrite: return url
        case .skip: return nil
        case .rename: return Converter.uniqueURL(url)
        }
    }

    /// Assigns every job its own output path before anything runs, so two sources that map to the same name
    /// (e.g. "Song.flac" and "Song.mp3" → "Song.m4a") can't overwrite each other while converting in parallel.
    /// Returns nil for a job that should be skipped.
    public static func planOutputs(_ targets: [URL], policy: ConflictPolicy) -> [URL?] {
        let fm = FileManager.default
        var claimed = Set<String>()
        func key(_ u: URL) -> String { u.standardizedFileURL.path.lowercased() }
        func taken(_ u: URL) -> Bool { claimed.contains(key(u)) || fm.fileExists(atPath: u.path) }
        return targets.map { target in
            var out = target
            let onDisk = fm.fileExists(atPath: target.path) && !claimed.contains(key(target))
            if claimed.contains(key(target)) || (onDisk && policy == .rename) {
                let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
                var i = 2
                repeat {
                    out = target.deletingLastPathComponent().appendingPathComponent("\(base) (\(i)).\(ext)")
                    i += 1
                } while taken(out)
            } else if onDisk && policy == .skip {
                return nil
            }
            claimed.insert(key(out))
            return out
        }
    }

    public static func run<Item: Sendable>(_ items: [Item], concurrency: Int,
                                           _ body: @escaping @Sendable (Item) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var iterator = items.makeIterator()
            for _ in 0..<max(1, concurrency) {
                guard let item = iterator.next() else { break }
                group.addTask { await body(item) }
            }
            while await group.next() != nil {
                if Task.isCancelled { group.cancelAll(); break }
                if let item = iterator.next() { group.addTask { await body(item) } }
            }
        }
    }
}
