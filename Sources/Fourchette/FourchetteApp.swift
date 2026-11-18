import AppKit
import SwiftUI

@main
struct FourchetteApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()
    @AppStorage("compactDensity") private var compact = false

    var body: some Scene {
        WindowGroup {
            MainWindow()
                .environment(model)
                .environment(\.theme, Theme(compact: compact))
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Repository…") { model.showOpenPanel() }.keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(model.recents, id: \.self) { url in
                        Button(url.lastPathComponent) { Task { await model.open(url) } }
                    }
                }
                Button("Close Tab") { if let id = model.selectedTab { model.close(id) } }
                    .keyboardShortcut("w")
                    .disabled(model.selectedTab == nil)
            }
            CommandGroup(after: .toolbar) {
                Toggle("Compact Rows", isOn: $compact)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Fonts.register()
        // Launched from `swift run` there is no bundle telling macOS this is a regular app.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        #if DEBUG
        // FOURCHETTE_SNAPSHOT=/path.png renders the main window to a PNG after a few seconds (for checking UI without screen-recording rights).
        if let path = ProcessInfo.processInfo.environment["FOURCHETTE_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let window = NSApp.windows.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                guard let view = window?.contentView?.superview ?? window?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return NSLog("snapshot: no window") }
                view.cacheDisplay(in: view.bounds, to: rep)
                do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
                catch { NSLog("snapshot: \(error)") }
            }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
