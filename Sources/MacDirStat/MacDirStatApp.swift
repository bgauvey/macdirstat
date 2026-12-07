import SwiftUI
import AppKit

@main
struct MacDirStatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("MacDirStat", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 640)
                .onAppear { model.handleLaunchArguments() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Folder…") { model.chooseFolderAndScan() }
                    .keyboardShortcut("o")
                Button("Show Volumes") { model.backToVolumes() }
                    .keyboardShortcut("n")
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .ready)
                Button("Refresh Selection") { if let s = model.selection.first { model.refresh(s) } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.phase != .ready || model.selection.isEmpty)
                Divider()
                Button("Reveal in Finder") { model.reveal(model.selection) }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model.selection.isEmpty)
                Button("Copy Path") { model.copyPaths(model.selection) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.selection.isEmpty)
                Divider()
                if !model.isRootUser && model.isAdmin {
                    Button("Relaunch as Administrator…") { model.relaunchAsAdmin() }
                }
            }
            CommandMenu("Treemap") {
                Button("Zoom In") { model.zoomIn() }
                    .keyboardShortcut("+")
                    .disabled(!model.canZoomIn)
                Button("Zoom Out") { model.zoomOut() }
                    .keyboardShortcut("-")
                    .disabled(model.treemapRoot?.parent == nil)
                Button("Show Whole Tree") { model.zoomReset() }
                    .keyboardShortcut("0")
                Divider()
                Button("Select Parent") { model.selectParent() }
                    .keyboardShortcut(.upArrow, modifiers: [.command])
                Button("Clear Extension Highlight") { model.highlightExt = nil }
                    .disabled(model.highlightExt == nil)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when run as a bare SwiftPM executable (no .app bundle).
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "MacDirStat", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
