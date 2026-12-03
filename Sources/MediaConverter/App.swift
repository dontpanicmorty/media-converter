import SwiftUI
import ConverterCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if let model { model.add(urls) } else { pending += urls }
        }
    }

    @MainActor func attach(_ model: AppModel) {
        self.model = model
        // File paths passed on the command line are added like dropped files.
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
        pending += args.map { URL(fileURLWithPath: $0) }
        if !pending.isEmpty { model.add(pending); pending.removeAll() }
        scheduleSnapshotIfRequested(model)
        if ProcessInfo.processInfo.environment["MC_DUMP_MENU"] != nil {
            // Debug aid: print the live menu bar (titles, items, shortcuts), then quit.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                for top in NSApp.mainMenu?.items ?? [] {
                    print("[\(top.title)]")
                    for item in top.submenu?.items ?? [] where !item.isSeparatorItem {
                        let key = item.keyEquivalent.isEmpty ? "" : "  ⌘\(item.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")\(item.keyEquivalentModifierMask.contains(.option) ? "⌥" : "")\(item.keyEquivalent)"
                        print("    \(item.title)\(key)")
                    }
                }
                fflush(stdout)
                NSApp.terminate(nil)
            }
        }
    }

    /// Debug aid: MC_SNAPSHOT=/path/prefix saves PNGs of the window (main list, editor, settings) without screen-recording permission.
    @MainActor private func scheduleSnapshotIfRequested(_ model: AppModel) {
        guard let prefix = ProcessInfo.processInfo.environment["MC_SNAPSHOT"] else { return }
        func snap(_ name: String) {
            for (i, w) in NSApp.windows.enumerated() where w.isVisible {
                guard let view = w.contentView?.superview ?? w.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)-\(name)-\(i).png"))
            }
            for (i, w) in NSApp.windows.enumerated() where w.isVisible {
                for (j, sheet) in [w.attachedSheet].compactMap({ $0 }).enumerated() {
                    guard let v = sheet.contentView?.superview ?? sheet.contentView,
                          let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)-\(name)-sheet\(i)\(j).png"))
                }
            }
        }
        if let pid = ProcessInfo.processInfo.environment["MC_SNAPSHOT_PROFILE"] { model.profileID = pid }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            snap("main")
            if let video = model.items.first(where: { $0.info?.hasVideo == true }) {
                model.selection = [video.id]
                var e = EditOptions(); e.rotation = 0; e.saturation = 1.4; e.brightness = 0.05
                var w = Watermark(); w.text = "Preview"; e.watermark = w
                video.edits = e
                model.showEditor = true
                try? await Task.sleep(for: .seconds(5))
                snap("editor")
                model.showEditor = false
                try? await Task.sleep(for: .seconds(1))
            }
            model.showProfileEditor = true
            try? await Task.sleep(for: .seconds(2))
            snap("settings")
            model.showProfileEditor = false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MediaConverterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Media Converter", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 520)
                .onAppear { delegate.attach(model) }
        }
        .defaultSize(width: 1180, height: 720)
        .commands { AppCommands(model: model) }
        Window("Media Converter Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 640, height: 720)
        Settings {
            PreferencesView().environment(model)
        }
    }
}
