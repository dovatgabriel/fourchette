import AppKit
import SwiftUI

@main
struct FourchetteApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()
    @AppStorage("compactDensity") private var compact = false
    @AppStorage("detailVisible") private var detailVisible = true

    var body: some Scene {
        WindowGroup {
            MainWindow()
                .environment(model)
                .environment(\.theme, Theme(compact: compact))
                .frame(minWidth: 720, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("Toggle Commit Detail") { detailVisible.toggle() }.keyboardShortcut("b")
            }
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

        WindowGroup("Commit", id: CommitWindow.id, for: CommitWindow.Ref.self) { $ref in
            if let ref {
                CommitWindow(ref: ref).environment(\.theme, Theme(compact: compact))
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 820)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Fonts.register()
        // Unbundled (`swift run`) the Dock would show a generic icon.
        if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
        // Launched from `swift run` there is no bundle telling macOS this is a regular app.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        // FOURCHETTE_SNAPSHOT=/path.png renders the main window to a PNG after a few seconds (for checking UI without screen-recording rights).
        let env = ProcessInfo.processInfo.environment
        if let path = env["FOURCHETTE_SNAPSHOT"] {
            // FOURCHETTE_SNAPSHOT_SIZE=WxH resizes the window first, to check narrow layouts.
            if let size = env["FOURCHETTE_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    NSApp.windows.filter(\.isVisible).max { $0.frame.width < $1.frame.width }?
                        .setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let window = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
                    .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                guard let view = window?.contentView?.superview ?? window?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    return NSLog("snapshot: no window among %@", NSApp.windows.map { "\(type(of: $0)) \($0.frame) visible=\($0.isVisible)" }.description)
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
                catch { NSLog("snapshot: \(error)") }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
