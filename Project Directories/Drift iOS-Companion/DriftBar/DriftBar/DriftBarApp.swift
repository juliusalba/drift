import SwiftUI
import AppKit
import UserNotifications

@main
struct DriftBarApp: App {
    @StateObject private var service = DriftService()
    @NSApplicationDelegateAdaptor(DriftAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(service: service)
                .onAppear {
                    service.startWatching()
                }
        } label: {
            MenuBarLabel(service: service)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - App delegate: start the assistant at launch, show job banners

final class DriftAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // One copy only: launchd (KeepAlive) and a manual open can both start DriftBar.
        // A copy that is still shutting down (a restart, a kill) gets two seconds to go.
        let me = NSRunningApplication.current
        func others() -> Bool {
            guard let id = Bundle.main.bundleIdentifier else { return false }
            return NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .contains { $0.processIdentifier != me.processIdentifier && !$0.isTerminated }
        }
        let debug = ["--today-window", "--activity-window", "--failure-window", "--storage-window", "--session-window", "--session-preview"].contains { CommandLine.arguments.contains($0) }
        if !debug {
            var waited = 0.0
            while others() && waited < 2 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                waited += 0.2
            }
            if others() {
                // Started by launchd: exit with an error so launchd tries again in 10 s and the
                // menu bar copy comes back once the other copy is gone. A clean exit here left
                // the menu bar empty until the next login (14 Dec 2026, #29).
                // Opened by hand while a copy runs: just quit.
                let byLaunchd = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.drift.bar.agent"
                exit(byLaunchd ? 75 : 0)
            }
        }
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            AssistantStore.shared.start()
            // `--today-window [dark|light]`: open the Today view in a normal window so it can
            // be screenshotted (a menu bar popover can't be opened from a script).
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--failure-window"), args.count > i + 1 {
                FailureWindowManager.shared.show(jobID: args[i + 1], fallbackTitle: args[i + 1], fallbackDetail: "")
            }
            // `--session-window <project folder>`: start a /drift-check session window (for captures).
            if let i = args.firstIndex(of: "--session-window"), args.count > i + 1 {
                DriftSessionWindowManager.shared.start(slashCommand: "/drift-check",
                                                       projectDirectory: URL(fileURLWithPath: args[i + 1]))
            }
            if let i = args.firstIndex(of: "--session-preview"), args.count > i + 2 {
                DriftSessionWindowManager.shared.preview(state: args[i + 1], projectDirectory: URL(fileURLWithPath: args[i + 2]))
            }
            if let i = args.firstIndex(of: "--activity-window") {
                let mode = args.count > i + 1 ? args[i + 1] : ""
                ActivityWindowManager.shared.show()
                if let w = NSApp.windows.first(where: { $0.title == "Drift Activity" }) {
                    if mode == "dark" { w.appearance = NSAppearance(named: .darkAqua) }
                    if mode == "light" { w.appearance = NSAppearance(named: .aqua) }
                }
            }
            for flag in ["--today-window", "--storage-window"] {
                guard let i = args.firstIndex(of: flag) else { continue }
                let mode = args.count > i + 1 ? args[i + 1] : ""
                let content: AnyView = flag == "--storage-window"
                    ? AnyView(StorageView(store: StorageStore.shared, confirmFirstSafe: args.contains("confirm")))
                    : AnyView(TodayView(store: AssistantStore.shared))
                let host = NSHostingView(rootView: content
                    .frame(width: 420, height: flag == "--storage-window" ? 620 : 1080)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let w = NSWindow(contentRect: NSRect(x: 80, y: 20, width: 420, height: flag == "--storage-window" ? 620 : 1080),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
                w.title = flag == "--storage-window" ? "Drift Storage" : "Drift Today"
                w.contentView = host
                if mode == "dark" { w.appearance = NSAppearance(named: .darkAqua) }
                if mode == "light" { w.appearance = NSAppearance(named: .aqua) }
                w.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                self.debugWindow = w
            }
        }
    }
    private var debugWindow: NSWindow?

    // Show banners even though a menu bar app counts as frontmost.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

// MARK: - Menu Bar Icon

struct MenuBarLabel: View {
    @ObservedObject var service: DriftService
    @ObservedObject private var assistant = AssistantStore.shared

    // One fixed-size template glyph in every state (#17): a dot while jobs run, a ring
    // when one failed in the last hour. The count lives in the menu, so the icon never
    // changes width and macOS never has to move it.
    var body: some View {
        Image(nsImage: DriftGlyph.image(state))
    }

    private var state: DriftGlyph.State {
        if !assistant.running.isEmpty { return .running }
        if assistant.failed.contains(where: { Date().timeIntervalSince($0.updated) < 3600 }) { return .attention }
        if let run = service.latestRun, run.summary.overallScore.scoreColor == .fail { return .attention }
        return .idle
    }

    private var statusText: String {
        let n = assistant.running.count
        return n > 0 ? "Drift: \(n) running" : "Drift"
    }
}

extension MenuBarLabel {
    var accessibilityDescription: String { statusText }
}

// MARK: - Settings Window Manager

final class SettingsWindowManager: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowManager()
    private var window: NSWindow?

    func open(service: DriftService) {
        // Close the menu bar popover by removing focus from it
        dismissMenuBarPopover()

        if let existing = window {
            if existing.isVisible {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            window = nil
        }

        let settingsView = SettingsView(service: service)
        let hostingView = NSHostingView(rootView: settingsView)

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        w.title = "Drift Settings"
        w.contentView = hostingView
        w.minSize = NSSize(width: 460, height: 500)
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.backgroundColor = NSColor.windowBackgroundColor
        w.makeKeyAndOrderFront(nil)

        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    private func dismissMenuBarPopover() {
        // Find and close any MenuBarExtra popover windows
        for win in NSApp.windows {
            let typeName = String(describing: type(of: win))
            if typeName.contains("StatusBar") || typeName.contains("MenuBarExtra") {
                win.close()
            }
        }
    }
}
