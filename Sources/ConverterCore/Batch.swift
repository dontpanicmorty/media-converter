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

/// A media file found when adding files, folders or .zip archives.
public struct FoundMedia: Sendable, Hashable {
    public var url: URL
    /// The folder (or extracted archive) it was added from; used to mirror the folder layout in the output.
    public var root: URL?
}

public enum MediaScanner {
    /// Expands folders recursively and extracts .zip archives, returning the media files inside in name order.
    public static func collect(_ urls: [URL]) -> [FoundMedia] {
        var found: [FoundMedia] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                found += scanFolder(url, root: url.deletingLastPathComponent())
            } else if url.pathExtension.lowercased() == "zip" {
                if let dir = try? unzip(url) { found += scanFolder(dir, root: dir.deletingLastPathComponent()) }
            } else if MediaProbe.isMedia(url) {
                found.append(FoundMedia(url: url, root: nil))
            }
        }
        return found
    }

    static func scanFolder(_ dir: URL, root: URL) -> [FoundMedia] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [FoundMedia] = []
        var zips: [URL] = []
        for case let u as URL in e {
            let ext = u.pathExtension.lowercased()
            if ext == "zip" { zips.append(u) }
            else if MediaProbe.isMedia(u) { files.append(FoundMedia(url: u, root: root)) }
        }
        for z in zips {
            if let out = try? unzip(z) { files += scanFolder(out, root: out.deletingLastPathComponent()) }
        }
        return files.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// Extracts a .zip into the app's cache folder with the system `ditto` tool.
    public static func unzip(_ zip: URL) throws -> URL {
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Media Converter/Unzipped", isDirectory: true)
        let dest = cache.appendingPathComponent(zip.deletingPathExtension().lastPathComponent, isDirectory: true)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dest.path]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: dest)
            throw MediaError.failed("Couldn't extract \(zip.lastPathComponent)")
        }
        try? FileManager.default.removeItem(at: dest.appendingPathComponent("__MACOSX"))
        return dest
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
