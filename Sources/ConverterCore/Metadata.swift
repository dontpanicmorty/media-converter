import Foundation
import AVFoundation

/// Tags normalized across ID3 (MP3), Vorbis comments (FLAC), iTunes (M4A/MP4) and QuickTime.
public struct Tags: Sendable, Hashable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var composer: String?
    public var genre: String?
    public var year: String?
    public var comment: String?
    public var track: Int?
    public var trackTotal: Int?
    public var disc: Int?
    public var discTotal: Int?
    /// Beats per minute exactly as the source has it, such as "128" or "97.6" (never rounded).
    public var bpm: String?
    public var artwork: Data?

    public init() {}

    public var isEmpty: Bool {
        title == nil && artist == nil && album == nil && track == nil && artwork == nil
    }
}

public struct MetadataOptions: Codable, Hashable, Sendable {
    /// Copy tags from the source file.
    public var copyTags = true
    /// Embed cover art (from the file, or a cover image in the same folder).
    public var embedArtwork = true
    /// Use a folder image (cover.jpg, folder.jpg, *front*.jpg …) when the file has no art.
    public var useFolderArtwork = true
    /// Fill a missing title / track number from the file name and album from the folder name.
    public var fillFromFileName = true
    public init() {}
}

public enum TagReader {
    /// Tags as the converter would write them for this file.
    public static func tags(for url: URL, options: MetadataOptions = MetadataOptions()) async -> Tags {
        await MetadataReader.read(asset: AVURLAsset(url: url), url: url, options: options)
    }
}

enum MetadataReader {
    static func read(asset: AVAsset, url: URL?, options: MetadataOptions) async -> Tags {
        var tags = Tags()
        guard options.copyTags || options.embedArtwork else { return tags }
        // M4A's "tmpo" field holds whole numbers only, so an exact BPM text tag, when present, wins over it.
        var exactBPM: String?, wholeBPM: String?
        let items = (try? await asset.load(.metadata)) ?? []
        for item in items {
            guard let id = item.identifier?.rawValue else { continue }
            let rawKey = id.components(separatedBy: "/").dropFirst().joined(separator: "/")
            let key = (rawKey.replacingOccurrences(of: "%A9", with: "©").removingPercentEncoding ?? rawKey).uppercased()
            let space = id.components(separatedBy: "/").first ?? ""
            if key == "APIC" || key == "PICTURE" || key == "METADATA_BLOCK_PICTURE"
                || id == AVMetadataIdentifier.iTunesMetadataCoverArt.rawValue
                || id == AVMetadataIdentifier.commonIdentifierArtwork.rawValue {
                if tags.artwork == nil, let data = try? await item.load(.dataValue) {
                    tags.artwork = ImageData.extractImage(from: data)
                }
                continue
            }
            guard let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                // iTunes BPM, track and disc numbers are binary.
                if id == AVMetadataIdentifier.iTunesMetadataBeatsPerMin.rawValue {
                    if let n = try? await item.load(.numberValue) { wholeBPM = wholeBPM ?? bpmValue(n.stringValue) }
                    else if let data = try? await item.load(.dataValue), data.count >= 2 {
                        let b = [UInt8](data); wholeBPM = wholeBPM ?? bpmValue(String(Int(b[b.count - 2]) << 8 | Int(b[b.count - 1])))
                    }
                    continue
                }
                if id == AVMetadataIdentifier.iTunesMetadataTrackNumber.rawValue
                    || id == AVMetadataIdentifier.iTunesMetadataDiscNumber.rawValue,
                   let data = try? await item.load(.dataValue), data.count >= 6 {
                    let b = [UInt8](data)
                    let n = Int(b[2]) << 8 | Int(b[3]), t = Int(b[4]) << 8 | Int(b[5])
                    if id == AVMetadataIdentifier.iTunesMetadataTrackNumber.rawValue {
                        tags.track = tags.track ?? (n > 0 ? n : nil); tags.trackTotal = tags.trackTotal ?? (t > 0 ? t : nil)
                    } else {
                        tags.disc = tags.disc ?? (n > 0 ? n : nil); tags.discTotal = tags.discTotal ?? (t > 0 ? t : nil)
                    }
                }
                continue
            }
            switch (space, key) {
            case (_, "TIT2"), ("vorb", "TITLE"), (_, "©NAM"):
                tags.title = tags.title ?? value
            case (_, "TPE1"), ("vorb", "ARTIST"), (_, "©ART"):
                tags.artist = tags.artist ?? value
            case (_, "TALB"), ("vorb", "ALBUM"), (_, "©ALB"):
                tags.album = tags.album ?? value
            case (_, "TPE2"), ("vorb", "ALBUMARTIST"), ("vorb", "ALBUM ARTIST"), (_, "AART"):
                tags.albumArtist = tags.albumArtist ?? value
            case (_, "TCOM"), ("vorb", "COMPOSER"), (_, "©WRT"):
                tags.composer = tags.composer ?? value
            case (_, "TCON"), ("vorb", "GENRE"), (_, "©GEN"):
                tags.genre = tags.genre ?? cleanGenre(value)
            case (_, "TYER"), (_, "TDRC"), ("vorb", "DATE"), ("vorb", "YEAR"), (_, "©DAY"):
                tags.year = tags.year ?? value
            case (_, "COMM"), ("vorb", "COMMENT"), ("vorb", "DESCRIPTION"), (_, "©CMT"):
                tags.comment = tags.comment ?? value
            case (_, "TRCK"), ("vorb", "TRACKNUMBER"):
                let (n, t) = parsePair(value); tags.track = tags.track ?? n; tags.trackTotal = tags.trackTotal ?? t
            case ("vorb", "TRACKTOTAL"), ("vorb", "TOTALTRACKS"):
                tags.trackTotal = tags.trackTotal ?? Int(value)
            case (_, "TPOS"), ("vorb", "DISCNUMBER"):
                let (n, t) = parsePair(value); tags.disc = tags.disc ?? n; tags.discTotal = tags.discTotal ?? t
            case ("vorb", "DISCTOTAL"), ("vorb", "TOTALDISCS"):
                tags.discTotal = tags.discTotal ?? Int(value)
            case (_, "TBPM"), ("vorb", "BPM"), ("vorb", "TEMPO"), ("itlk", "COM.APPLE.ITUNES.BPM"):
                exactBPM = exactBPM ?? bpmValue(value)
            case (_, "TMPO"):
                wholeBPM = wholeBPM ?? bpmValue(value)
            default:
                break
            }
        }
        tags.bpm = exactBPM ?? wholeBPM
        // Common-key fallback for anything the explicit mapping missed (QuickTime, etc.).
        let common = (try? await asset.load(.commonMetadata)) ?? []
        for item in common {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyArtwork {
                if tags.artwork == nil, let d = try? await item.load(.dataValue) { tags.artwork = ImageData.extractImage(from: d) }
                continue
            }
            guard let v = try? await item.load(.stringValue), !v.isEmpty else { continue }
            switch key {
            case .commonKeyTitle: tags.title = tags.title ?? v
            case .commonKeyArtist, .commonKeyCreator: tags.artist = tags.artist ?? v
            case .commonKeyAlbumName: tags.album = tags.album ?? v
            case .commonKeyType: tags.genre = tags.genre ?? v
            default: break
            }
        }

        if !options.copyTags {
            let art = tags.artwork; tags = Tags(); tags.artwork = art
        }
        if let url, options.fillFromFileName { fillFromPath(&tags, url: url) }
        if !options.embedArtwork { tags.artwork = nil }
        else if tags.artwork == nil, options.useFolderArtwork, let url {
            tags.artwork = FolderArtwork.find(near: url)
        }
        return tags
    }

    /// A BPM tag's value, exact and unrounded: "97.6", "128.00" → "128", "128 BPM" → "128", "97,6" → "97.6".
    /// nil when it isn't a plausible tempo.
    static func bpmValue(_ s: String?) -> String? {
        guard let s else { return nil }
        let digits = s.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "." || $0 == "," }
        guard let v = Decimal(string: digits.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")),
              v >= 1, v < 1000 else { return nil }
        return "\(v)"
    }

    static func parsePair(_ s: String) -> (Int?, Int?) {
        let parts = s.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        return (parts.first ?? nil, parts.count > 1 ? parts[1] : nil)
    }

    /// ID3v1 genres stored as "(17)" or "17".
    static func cleanGenre(_ s: String) -> String {
        let digits = s.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        if let n = Int(digits), n >= 0, n < id3Genres.count { return id3Genres[n] }
        return s
    }

    static func fillFromPath(_ tags: inout Tags, url: URL) {
        let base = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespaces)
        // "04 Smooth Operator", "08. Centurion", "1-02 Song" (disc-track)
        let pattern = #"^(?:(\d{1,2})[-.])?(\d{1,3})[\s.\-_)]+(.+)$"#
        if let re = try? NSRegularExpression(pattern: pattern),
           let m = re.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)) {
            func group(_ i: Int) -> String? {
                guard let r = Range(m.range(at: i), in: base) else { return nil }
                return String(base[r])
            }
            if tags.track == nil, let t = group(2).flatMap(Int.init) { tags.track = t }
            if tags.disc == nil, let d = group(1).flatMap(Int.init) { tags.disc = d }
            if tags.title == nil, let t = group(3) { tags.title = t.trimmingCharacters(in: .whitespaces) }
        }
        if tags.title == nil { tags.title = base }
        if tags.album == nil {
            let folder = url.deletingLastPathComponent().lastPathComponent
            if !folder.isEmpty, folder != "/" { tags.album = folder }
        }
    }

    static let id3Genres = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz",
        "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal",
        "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel",
        "Noise", "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
        "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk",
        "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk",
        "Jungle", "Native American", "Cabaret", "New Wave", "Psychadelic", "Rave", "Showtunes", "Trailer", "Lo-Fi",
        "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock"]
}

enum ImageData {
    /// AVFoundation hands back either the raw image or a full ID3/FLAC picture frame; find the image inside.
    static func extractImage(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFF, 0xD8]) || bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF], png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]
        let limit = min(bytes.count, 4096)
        for i in 0..<limit {
            if bytes.count - i > 3, Array(bytes[i..<i + 3]) == jpeg { return data.subdata(in: data.startIndex + i..<data.endIndex) }
            if bytes.count - i > 6, Array(bytes[i..<i + 6]) == png { return data.subdata(in: data.startIndex + i..<data.endIndex) }
        }
        return nil
    }

    static func isPNG(_ d: Data) -> Bool { d.starts(with: [0x89, 0x50, 0x4E, 0x47]) }
}

/// Finds cover art saved next to audio files (common in downloaded albums).
public enum FolderArtwork {
    nonisolated(unsafe) private static var cache: [String: Data?] = [:]
    private static let lock = NSLock()

    public static func find(near file: URL) -> Data? {
        let dir = file.deletingLastPathComponent()
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[dir.path] { return hit }
        let result = search(dir)
        cache[dir.path] = result
        return result
    }

    private static func search(_ dir: URL) -> Data? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        let images = names.filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
        func score(_ name: String) -> Int {
            let n = name.lowercased()
            if n.hasPrefix("tn_") || n.contains("thumb") && !n.contains("ia_thumb") { return 1 }
            if n.contains("back") || n.contains("cd") && !n.contains("cover") || n.contains("inlay") { return 0 }
            if n.hasPrefix("cover.") || n.hasPrefix("folder.") || n.hasPrefix("front.") { return 6 }
            if n.contains("front") { return 5 }
            if n.contains("cover") || n.contains("folder") || n.contains("album") { return 4 }
            return 2
        }
        func size(_ name: String) -> Int {
            (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)[.size] as? Int) ?? 0
        }
        guard let best = images.filter({ score($0) > 0 })
            .max(by: { (score($0), size($0)) < (score($1), size($1)) }) else { return nil }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(best)), data.count < 12_000_000 else { return nil }
        return data
    }
}

enum MetadataWriter {
    /// iTunes-style items for M4A / M4B / M4R / MP4 / MOV / M4V.
    static func iTunesItems(_ t: Tags) -> [AVMetadataItem] {
        var out: [AVMetadataItem] = []
        func add(_ id: AVMetadataIdentifier, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            let m = AVMutableMetadataItem(); m.identifier = id; m.value = value as NSString
            m.dataType = kCMMetadataBaseDataType_UTF8 as String; out.append(m)
        }
        add(.iTunesMetadataSongName, t.title)
        add(.iTunesMetadataArtist, t.artist)
        add(.iTunesMetadataAlbum, t.album)
        add(.iTunesMetadataAlbumArtist, t.albumArtist)
        add(.iTunesMetadataComposer, t.composer)
        add(.iTunesMetadataUserGenre, t.genre)
        add(.iTunesMetadataReleaseDate, t.year)
        add(.iTunesMetadataUserComment, t.comment)
        add(.iTunesMetadataEncodingTool, "Media Converter")
        func pair(_ id: AVMetadataIdentifier, _ n: Int?, _ total: Int?, length: Int) {
            guard let n else { return }
            var b = [UInt8](repeating: 0, count: length)
            b[2] = UInt8((n >> 8) & 0xFF); b[3] = UInt8(n & 0xFF)
            let tt = total ?? 0; b[4] = UInt8((tt >> 8) & 0xFF); b[5] = UInt8(tt & 0xFF)
            let m = AVMutableMetadataItem(); m.identifier = id; m.value = Data(b) as NSData
            m.dataType = kCMMetadataBaseDataType_RawData as String; out.append(m)
        }
        pair(.iTunesMetadataTrackNumber, t.track, t.trackTotal, length: 8)
        pair(.iTunesMetadataDiscNumber, t.disc, t.discTotal, length: 6)
        if let bpm = t.bpm {
            // The exact value, as the standard iTunes text tag "com.apple.iTunes" / "BPM".
            let exact = AVMutableMetadataItem()
            exact.identifier = AVMetadataItem.identifier(forKey: "com.apple.iTunes.BPM" as NSString,
                                                         keySpace: AVMetadataKeySpace(rawValue: "itlk"))
            exact.value = bpm as NSString; exact.dataType = kCMMetadataBaseDataType_UTF8 as String
            out.append(exact)
            // Music.app's BPM field ("tmpo") holds whole numbers only, so it is filled only when the BPM is whole:
            // a value like 97.6 is never rounded.
            if let whole = Int(bpm), let n = Int16(exactly: whole) {
                let m = AVMutableMetadataItem(); m.identifier = .iTunesMetadataBeatsPerMin
                m.value = NSNumber(value: n); m.dataType = kCMMetadataBaseDataType_SInt16 as String
                out.append(m)
            }
        }
        if let art = t.artwork {
            let m = AVMutableMetadataItem(); m.identifier = .iTunesMetadataCoverArt; m.value = art as NSData
            m.dataType = (ImageData.isPNG(art) ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            out.append(m)
        }
        return out
    }

    /// Rewrites a FLAC file's metadata blocks with Vorbis comments and a front-cover PICTURE block.
    static func writeFLACTags(_ t: Tags, to url: URL) throws {
        let data = try Data(contentsOf: url)
        let b = [UInt8](data)
        guard b.count > 8, Array(b[0..<4]) == Array("fLaC".utf8) else { return }
        var pos = 4
        var blocks: [(type: UInt8, body: [UInt8])] = []
        var last = false
        while !last, pos + 4 <= b.count {
            last = b[pos] & 0x80 != 0
            let type = b[pos] & 0x7F
            let len = Int(b[pos + 1]) << 16 | Int(b[pos + 2]) << 8 | Int(b[pos + 3])
            guard pos + 4 + len <= b.count else { return }
            let body = Array(b[(pos + 4)..<(pos + 4 + len)])
            if type != 4 && type != 6 && type != 1 { blocks.append((type, body)) }
            pos += 4 + len
        }
        var comments: [String] = []
        func c(_ k: String, _ v: String?) { if let v, !v.isEmpty { comments.append("\(k)=\(v)") } }
        c("TITLE", t.title); c("ARTIST", t.artist); c("ALBUM", t.album); c("ALBUMARTIST", t.albumArtist)
        c("COMPOSER", t.composer); c("GENRE", t.genre); c("DATE", t.year); c("COMMENT", t.comment)
        c("TRACKNUMBER", t.track.map(String.init)); c("TRACKTOTAL", t.trackTotal.map(String.init))
        c("DISCNUMBER", t.disc.map(String.init)); c("DISCTOTAL", t.discTotal.map(String.init))
        c("BPM", t.bpm)
        func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { le32(v).reversed() }
        var vc: [UInt8] = []
        let vendor = Array("Media Converter".utf8)
        vc += le32(vendor.count) + vendor + le32(comments.count)
        for s in comments { let u = Array(s.utf8); vc += le32(u.count) + u }
        blocks.append((4, vc))
        if let art = t.artwork, art.count < 0xFFFFFF - 1024 {
            let mime = Array((ImageData.isPNG(art) ? "image/png" : "image/jpeg").utf8)
            var pic: [UInt8] = be32(3) + be32(mime.count) + mime + be32(0)
            pic += be32(0) + be32(0) + be32(0) + be32(0) + be32(art.count) + [UInt8](art)
            blocks.append((6, pic))
        }
        blocks.append((1, [UInt8](repeating: 0, count: 4096)))   // padding for later tag edits
        var out = Data("fLaC".utf8)
        for (i, blk) in blocks.enumerated() {
            let isLast = i == blocks.count - 1
            out.append(blk.type | (isLast ? 0x80 : 0))
            out.append(contentsOf: [UInt8((blk.body.count >> 16) & 0xFF), UInt8((blk.body.count >> 8) & 0xFF), UInt8(blk.body.count & 0xFF)])
            out.append(contentsOf: blk.body)
        }
        out.append(data.subdata(in: pos..<data.count))
        try out.write(to: url, options: .atomic)
    }
}
