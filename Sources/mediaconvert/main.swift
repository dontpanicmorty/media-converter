import Foundation
import ConverterCore

let usage = """
mediaconvert – convert audio and video with the Media Converter engine (native Apple Silicon).

USAGE: mediaconvert [options] <file | folder | .zip | .rar | .7z> ...

  -p, --profile ID        Output profile (default: m4a). See --list-profiles.
  -o, --output DIR        Output folder (default: next to each source file).
      --flat              Don't recreate the source folder layout inside --output.
  -j, --jobs N            Files converted at once (default: \(BatchRunner.defaultConcurrency)).
      --overwrite         Replace existing output files.
      --skip-existing     Skip files whose output already exists.
      --merge FILE        Join all inputs, in order, into one output FILE.

  Overrides:  --codec aac|heAAC|alac|flac|pcm|opus|matchSource  --bitrate KBPS
              --samplerate HZ  --channels 1|2  --bitdepth 16|24|32
              --size WxH  --fps N  --vbitrate KBPS  --vcodec h264|hevc|prores422|prores4444
  Edits:      --start SEC  --end SEC  --volume PERCENT  --rotate 90|180|270  --flip h|v
              --brightness -1..1  --contrast 0..2  --saturation 0..2  --hue DEG  --deinterlace
              --crop L,T,W,H  --watermark TEXT  --audio-track N
  Tags:       --no-tags  --no-artwork  --no-folder-art  --no-filename-tags

      --list-profiles     Show built-in and saved profiles.
      --probe             Print media info and exit.
      --log FILE          Write a tab-separated result log.
  -h, --help
"""

var args = Array(CommandLine.arguments.dropFirst())
var profileID = "m4a"
var outputDir: URL?
var flat = false
var jobs = BatchRunner.defaultConcurrency
var policy = ConflictPolicy.rename
var mergeOutput: URL?
var edits = EditOptions()
var meta = MetadataOptions()
var inputs: [URL] = []
var logURL: URL?
var probeOnly = false
var overrides: [(inout Profile) -> Void] = []

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(2)
}

func next(_ flag: String) -> String {
    guard !args.isEmpty else { fail("\(flag) needs a value") }
    return args.removeFirst()
}
func num(_ flag: String) -> Double {
    let v = next(flag)
    guard let d = Double(v) else { fail("\(flag): '\(v)' isn't a number") }
    return d
}

while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-h", "--help": print(usage); exit(0)
    case "-p", "--profile": profileID = next(a)
    case "-o", "--output": outputDir = URL(fileURLWithPath: (next(a) as NSString).expandingTildeInPath)
    case "--flat": flat = true
    case "-j", "--jobs": jobs = max(1, Int(num(a)))
    case "--overwrite": policy = .overwrite
    case "--skip-existing": policy = .skip
    case "--merge": mergeOutput = URL(fileURLWithPath: (next(a) as NSString).expandingTildeInPath)
    case "--codec":
        let v = next(a); guard let c = AudioCodec(rawValue: v) else { fail("unknown codec \(v)") }
        overrides.append { $0.audio.codec = c }
    case "--bitrate": let v = Int(num(a) * 1000); overrides.append { $0.audio.bitrate = v }
    case "--samplerate": let v = num(a); overrides.append { $0.audio.sampleRate = v }
    case "--channels": let v = Int(num(a)); overrides.append { $0.audio.channels = v }
    case "--bitdepth": let v = Int(num(a)); overrides.append { $0.audio.bitDepth = v }
    case "--size":
        let p = next(a).lowercased().split(whereSeparator: { $0 == "x" || $0 == "*" }).compactMap { Int($0) }
        guard p.count == 2 else { fail("--size expects WxH") }
        overrides.append { $0.video?.width = p[0]; $0.video?.height = p[1] }
    case "--fps": let v = num(a); overrides.append { $0.video?.frameRate = v }
    case "--vbitrate": let v = Int(num(a) * 1000); overrides.append { $0.video?.bitrate = v }
    case "--vcodec":
        let v = next(a); guard let c = VideoCodec(rawValue: v) else { fail("unknown video codec \(v)") }
        overrides.append { $0.video?.codec = c }
    case "--start": edits.trimStart = num(a)
    case "--end": edits.trimEnd = num(a)
    case "--volume": edits.volume = num(a) / 100
    case "--rotate": edits.rotation = Int(num(a))
    case "--flip": let v = next(a); if v.contains("h") { edits.flipHorizontal = true }; if v.contains("v") { edits.flipVertical = true }
    case "--brightness": edits.brightness = num(a)
    case "--contrast": edits.contrast = num(a)
    case "--saturation": edits.saturation = num(a)
    case "--hue": edits.hue = num(a)
    case "--deinterlace": edits.deinterlace = true
    case "--crop":
        let p = next(a).split(separator: ",").compactMap { Double($0) }
        guard p.count == 4 else { fail("--crop expects L,T,W,H") }
        edits.crop = CropRect(left: p[0], top: p[1], width: p[2], height: p[3])
    case "--watermark": var w = Watermark(); w.text = next(a); edits.watermark = w
    case "--audio-track": edits.audioTrack = Int(num(a))
    case "--no-tags": meta.copyTags = false
    case "--no-artwork": meta.embedArtwork = false
    case "--no-folder-art": meta.useFolderArtwork = false
    case "--no-filename-tags": meta.fillFromFileName = false
    case "--log": logURL = URL(fileURLWithPath: (next(a) as NSString).expandingTildeInPath)
    case "--probe": probeOnly = true
    case "--list-profiles":
        for p in ProfileStore.shared.all() {
            print("\(p.id.padding(toLength: 18, withPad: " ", startingAt: 0)) \(p.category.padding(toLength: 16, withPad: " ", startingAt: 0)) \(p.name)")
        }
        exit(0)
    default:
        if a.hasPrefix("-") { fail("unknown option \(a)\n\n\(usage)") }
        inputs.append(URL(fileURLWithPath: (a as NSString).expandingTildeInPath))
    }
}

guard !inputs.isEmpty else { print(usage); exit(1) }
guard var profile = ProfileStore.shared.profile(id: profileID) else { fail("unknown profile '\(profileID)' (see --list-profiles)") }
for o in overrides { o(&profile) }

let scanned = MediaScanner.collect(inputs)
for f in scanned { if let e = f.error { print("FAIL  \(e)") } }
let found = scanned.filter { $0.error == nil }
guard !found.isEmpty else { fail("No media files found.") }

final class Stats: @unchecked Sendable {
    let lock = NSLock()
    var done = 0, ok = 0, skipped = 0, failed: [(URL, String)] = [], log: [String] = []
    let start = Date()
    func record(_ line: String, log entry: String, ok isOK: Bool? = nil, failure: (URL, String)? = nil) {
        lock.lock(); defer { lock.unlock() }
        done += 1
        if isOK == true { ok += 1 } else if isOK == nil { skipped += 1 }
        if let failure { failed.append(failure) }
        log.append(entry)
        print(line.replacingOccurrences(of: "{n}", with: "\(done)"))
        fflush(stdout)
    }
}

if probeOnly {
    for f in found {
        do {
            let info = try await MediaProbe.probe(f.url)
            print("\(f.url.path)\n  \(String(format: "%.1f", info.duration)) s · \(info.formatSummary) · \(info.audioTracks.count) audio, \(info.subtitleTrackCount) subtitle track(s)")
            let t = await TagReader.tags(for: f.url, options: { var o = MetadataOptions(); o.fillFromFileName = false; o.useFolderArtwork = false; return o }())
            print("  tags: title=\(t.title ?? "-") | artist=\(t.artist ?? "-") | album=\(t.album ?? "-") | albumArtist=\(t.albumArtist ?? "-") | genre=\(t.genre ?? "-") | year=\(t.year ?? "-") | track=\(t.track.map(String.init) ?? "-")/\(t.trackTotal.map(String.init) ?? "-") | disc=\(t.disc.map(String.init) ?? "-") | artwork=\(t.artwork.map { "\($0.count) bytes" } ?? "none")")
        } catch { print("\(f.url.path)\n  ERROR \(error.localizedDescription)") }
    }
    exit(0)
}

let stats = Stats()
let total = found.count

if let mergeOutput {
    let req = ConversionRequest(inputs: found.map(\.url), output: mergeOutput, profile: profile, edits: edits, metadata: meta)
    do {
        let r = try await Converter.convert(req) { p in print(String(format: "\rmerging %3.0f%%", p * 100), terminator: ""); fflush(stdout) }
        print("\nOK  \(r.output.path)  (\(r.detail))")
        exit(0)
    } catch { fail("\nFAILED: \(error.localizedDescription)") }
}

let runProfile = profile, runPolicy = policy, runEdits = edits, runMeta = meta, runOut = outputDir, runFlat = flat
print("Converting \(total) file(s) with profile '\(profile.name)' using \(jobs) parallel job(s)…")
let targets = found.map { item in
    // A file from an archive is saved next to the archive, in a folder named after it, never in the extraction cache.
    if runOut == nil, let archive = item.archive {
        return Converter.outputURL(for: item.url, container: runProfile.container,
                                   outputFolder: archive.deletingLastPathComponent(), mirrorRoot: item.root)
    }
    return Converter.outputURL(for: item.url, container: runProfile.container, outputFolder: runOut, mirrorRoot: runFlat ? nil : item.root)
}
let planned = BatchRunner.planOutputs(targets, policy: runPolicy)
struct Job: Sendable { let item: FoundMedia; let target: URL; let out: URL? }
let jobList = zip(found, zip(targets, planned)).map { Job(item: $0, target: $1.0, out: $1.1) }
await BatchRunner.run(jobList, concurrency: jobs) { job in
    let item = job.item, target = job.target
    let shown = item.root.map { String(item.url.path.dropFirst($0.path.count + 1)) } ?? item.url.lastPathComponent
    guard let out = job.out else {
        stats.record("[{n}/\(total)] SKIP  \(shown) (output exists)", log: "SKIP\t\(item.url.path)\t\(target.path)\t")
        return
    }
    let started = Date()
    do {
        let r = try await Converter.convert(ConversionRequest(inputs: [item.url], output: out, profile: runProfile, edits: runEdits, metadata: runMeta))
        let secs = String(format: "%.1fs", Date().timeIntervalSince(started))
        stats.record("[{n}/\(total)] OK    \(shown)  →  \(r.detail)  (\(secs))",
                     log: "OK\t\(item.url.path)\t\(out.path)\t\(r.detail)", ok: true)
    } catch {
        stats.record("[{n}/\(total)] FAIL  \(shown): \(error.localizedDescription)",
                     log: "FAIL\t\(item.url.path)\t\(out.path)\t\(error.localizedDescription)", ok: false,
                     failure: (item.url, error.localizedDescription))
    }
}

let elapsed = Date().timeIntervalSince(stats.start)
print(String(format: "\nDone in %.0f min %.0f s: %d converted, %d skipped, %d failed.", (elapsed / 60).rounded(.down),
             elapsed.truncatingRemainder(dividingBy: 60), stats.ok, stats.skipped, stats.failed.count))
for (u, e) in stats.failed { print("  FAILED \(u.path): \(e)") }
if let logURL {
    try? (["status\tsource\toutput\tdetail"] + stats.log).joined(separator: "\n").write(to: logURL, atomically: true, encoding: .utf8)
}
exit(stats.failed.isEmpty ? 0 : 1)
