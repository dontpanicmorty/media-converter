# Media Converter

A native Apple Silicon (arm64) macOS app that replaces two Intel-only converters, **MP4 / MP3 Converter** and **FLAC Converter**. It is built on Apple's own media frameworks (AVFoundation, AudioToolbox, Core Image), so it needs no Rosetta and no Homebrew. Its one bundled helper is 7-Zip, for opening archives (see [Third-party software](#third-party-software)).

## Build and install

Requires the Xcode command-line tools (Swift 5.10 or later) and macOS 14 or later.

```bash
scripts/build_app.sh            # builds build/Media Converter.app
scripts/build_app.sh --install  # also copies it to /Applications
```

The app bundles the command-line tool at `Media Converter.app/Contents/MacOS/mediaconvert`. Each build downloads 7-Zip's official macOS release, checks it against its published SHA-256 and builds it into the app; the app uses only that copy.

## What it does

| Feature (from the original apps) | Where |
|---|---|
| Add files, folders (recursive) and `.zip`, `.rar` and `.7z` archives; drag and drop; "Open With" from Finder | Toolbar, drop zone |
| Report view and list view | Toolbar toggle |
| Output profiles for audio and video, plus a per-file output format | Format menu, Output column |
| Settings: video encoder, resolution (presets or custom `W×H`), aspect ratio, frame rate and bitrate; audio encoder, bitrate, sample rate, channels and bit depth | **Settings…** |
| Save your own profiles (User Defined) | Settings → **Save as…** |
| Trim with exact times, "Trim From" / "Trim To" at the playhead, and selected length | Edit → Trim |
| Crop (left/top/width/height, keep aspect ratio Original / 16:9 / 4:3 / 1:1) and zoom mode (Letterbox / Medium / Pan & Scan / Full) | Edit → Crop & Rotate |
| Rotate 90° and flip horizontal / vertical | Edit → Crop & Rotate |
| Effects: brightness, contrast, saturation, hue, volume, deinterlace, with a live output preview | Edit → Effects |
| Text or image watermark (font, size, colour, position, opacity) | Edit → Watermark |
| Choose the audio track; keep subtitle tracks | Edit → Audio & Subtitles |
| Merge several files into one | **Merge into one file** |
| Extract audio from video | Choose an audio profile for a video file |
| Output folder or same folder as the source, keep folder structure, conflict handling, parallel jobs | Bottom bar, Preferences (⌘,) |
| Copy tags and cover art (ID3, Vorbis comments, iTunes), including BPM; use folder cover images; fill missing tags from file names | Preferences |
| Move originals to the Trash after they convert | **Move originals to Trash** |

### Archives

`.zip`, `.rar` and `.7z` archives are opened with 7-Zip, the engine PeaZip uses for these formats, rather than macOS's own unpacking. Archives inside added folders, and archives inside archives, are opened too. For a RAR split into parts (`name.part1.rar`, `name.part2.rar` …), add the first part. Password-protected archives aren't supported; they show an error in the Status column.

Files from an archive are converted next to the archive, into a folder named after it, unless you choose an output folder. With **Move originals to Trash** on, an archive moves to the Trash once every file in it has converted.

### BPM

A BPM (tempo) tag in the source (ID3 `TBPM`, a Vorbis `BPM` comment or an iTunes BPM tag) is copied exactly, never rounded: 97.6 stays 97.6. M4A, M4B, M4R and MP4 output stores it as the standard iTunes text tag `com.apple.iTunes` / `BPM`, and FLAC output as a `BPM` comment. Music.app's own BPM field holds whole numbers only, so it is filled only when the BPM is a whole number. Files without a BPM tag get none: the app doesn't estimate tempo.

### Move originals to Trash

When **Move originals to Trash** is on, each original moves to the Trash right after it converts successfully. Files that fail, are skipped or are stopped are kept, and so is an original that the output replaced. It's off until you turn it on, and the app remembers your choice.

### Formats

- **Inputs (decoded by macOS):** MP3, FLAC, M4A/AAC, ALAC, WAV, AIFF, CAF, AC-3/E-AC-3, AMR, MP4, MOV, M4V, 3GP, MTS/M2TS/TS.
- **Audio outputs:** M4A (AAC, HE-AAC, ALAC or "Match source"), M4B, M4R, AAC (ADTS), FLAC, WAV, AIFF, CAF (AAC, ALAC, PCM or Opus).
- **Video outputs:** MP4, M4V (H.264, HEVC) and MOV (H.264, HEVC, ProRes 422/4444), with AAC, ALAC or PCM audio.

The default format is **M4A – Apple Lossless (ALAC)**, M4A at its highest audio quality. The app remembers the last format you picked.

The **M4A – Match source** profile picks the output codec from the source:

- Lossless sources (FLAC, WAV, AIFF) become Apple Lossless.
- Lossy sources (MP3) become AAC: 256 kbps, or 192 kbps when the source is below 160 kbps.
- AAC that's already inside an MP4 or M4A is copied without re-encoding. It's lossless and near-instant.

### Not supported

macOS can't encode MP3, OGG Vorbis, WMA or MP2, and can't decode MKV, AVI, WMV, FLV or WebM. Supporting those would mean bundling FFmpeg, which this build deliberately leaves out. For MP3-compatible output, use AAC (M4A), which plays everywhere MP3 does.

### Menus and keyboard shortcuts

<details>
<summary>What each menu holds, with its shortcuts (click to expand)</summary>

**Media Converter (app menu)**

| Item | Shortcut |
| --- | --- |
| About Media Converter | – |
| Settings… | ⌘, |
| Quit Media Converter | ⌘Q |

**File**

| Item | Shortcut |
| --- | --- |
| Add Files… | ⌘O |
| Add Folder… | ⇧⌘O |
| Choose Output Folder… | ⇧⌘S |
| Save Next to Source Files | – |
| Open Output Folder | – |
| Show Converted Files in Finder | ⇧⌘R |
| Close | ⌘W |

**Edit**

| Item | Shortcut |
| --- | --- |
| Undo | ⌘Z |
| Redo | ⇧⌘Z |
| Cut | ⌘X |
| Copy | ⌘C |
| Paste | ⌘V |
| Delete | – |
| Select All | ⌘A |
| Edit Selected File… | ⌘E |
| Reset Edits on Selected Files | – |
| Select All Files | ⇧⌘A |
| Move Selected Up | ⌥⌘↑ |
| Move Selected Down | ⌥⌘↓ |
| Remove Selected Files | ⌘⌫ |
| Clear List | ⇧⌘⌫ |

**View**

| Item | Shortcut |
| --- | --- |
| Report View | ⌘1 |
| List View | ⌘2 |
| Enter Full Screen | ⌃⌘F |

**Tools**

| Item | Shortcut |
| --- | --- |
| Convert | ⌘↩ |
| Stop | ⌘. |
| Reset Finished Files | – |
| Profile Settings… | ⌥⌘, |
| Merge into One File | – |
| Keep Folder Structure | – |
| Copy Command-Line Tool Path | – |
| Clear Extracted Archive Cache | – |

**Window**

| Item | Shortcut |
| --- | --- |
| Minimize | ⌘M |
| Zoom | – |
| Bring All to Front | – |
| The app's windows | – |

**Help**

| Item | Shortcut |
| --- | --- |
| Media Converter Help | ⌘? |
| Supported Formats | – |

</details>

## Command line

```bash
mediaconvert -p m4a -o ~/Music/Converted ~/Music/Downloads      # whole folder, mirrored layout
mediaconvert -p flac --start 30 --end 90 song.mp3                # trimmed FLAC next to the source
mediaconvert -p mp4-h264-720 --rotate 90 --watermark "Demo" clip.mov
mediaconvert --merge "All.m4a" -p m4a-aac-256 part1.mp3 part2.mp3
mediaconvert --list-profiles
mediaconvert --probe file.flac                                   # format and tags
```

Run `mediaconvert --help` for every option.

## Layout

```
Sources/ConverterCore/   engine: profiles, probing, tags, audio and video pipelines, frame effects, batch helpers
Sources/MediaConverter/  SwiftUI app
Sources/mediaconvert/    command-line tool
scripts/                 build_app.sh (bundle and ad-hoc sign), make_icon.swift
```

## Third-party software

The app bundles **7-Zip** (`Contents/Helpers/7zz`) by Igor Pavlov, from [7-zip.org](https://www.7-zip.org) and its [official GitHub releases](https://github.com/ip7z/7zip/releases). It is free software under the GNU LGPL, with the unRAR license restriction for its RAR code (it may only extract RAR archives). The full license is in `Contents/Resources/7-Zip License.txt`.
