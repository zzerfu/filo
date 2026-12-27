import AppKit
import FiloCore
import Quartz
import SwiftUI

@MainActor
final class FiloAppDelegate: NSObject, NSApplicationDelegate {
    static weak var activeTabManager: TabManager?

    private var isTerminating = false
    private var didCleanupMainResources = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettings.shared
        settings.appearanceMode.apply()
        FloatingShelfController.shared.start(settings: settings)
        GlobalHotKeyManager.shared.register(shortcut: settings.globalSearchShortcut) {
            LightningSearchPanelController.shared.toggle()
        }
        // Warm up local Lightning Search index in background
        let roots = LocalFileIndex.shared.defaultIndexRoots(scopeManager: SecurityScopeManager.shared)
        LocalFileIndex.shared.rebuildIndex(roots: roots)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating {
            return .terminateLater
        }
        cleanupMainResources(app: sender)
        DmgMounter.shared.cancelActiveOperations()

        guard !DmgMounter.shared.activeMounts().isEmpty else {
            return .terminateNow
        }

        isTerminating = true
        // Keep the main RunLoop alive while detaching read-only DMGs off-thread so DiskArbitration /
        // Dock Quit never deadlocks or beachballs; hard-bounded to <= 2s before replying.
        DmgMounter.shared.detachAllForTermination(timeoutPerVolume: 1.5) {
            DispatchQueue.main.async {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanupMainResources(app: NSApp)
        ArchivePreviewCache.shared.cleanup()
        ArchiveExtractor.cleanupStagingDirectory()
        // Never block the main thread inside applicationWillTerminate.
        DmgMounter.shared.detachAllNonBlocking()
    }

    private func cleanupMainResources(app: NSApplication?) {
        guard !didCleanupMainResources else { return }
        didCleanupMainResources = true

        Self.activeTabManager?.stopAllTabsForTermination()
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().orderOut(nil)
        }
        GlobalHotKeyManager.shared.unregister()
        FloatingShelfController.shared.stop()
        SecurityScopeManager.shared.stopAllActiveScopes()
        app?.windows.forEach { $0.orderOut(nil) }
    }
}

@main
struct FiloApp: App {
    @NSApplicationDelegateAdaptor(FiloAppDelegate.self) private var appDelegate

    @StateObject private var settings: AppSettings
    @StateObject private var scopeManager: SecurityScopeManager
    @StateObject private var clipboard: FileClipboard
    @StateObject private var tabManager: TabManager

    init() {
        let settings = AppSettings.shared
        let scopeManager = SecurityScopeManager.shared
        let clipboard = FileClipboard.shared
        let tabManager = TabManager(settings: settings, scopeManager: scopeManager)
        FiloAppDelegate.activeTabManager = tabManager

        _settings = StateObject(wrappedValue: settings)
        _scopeManager = StateObject(wrappedValue: scopeManager)
        _clipboard = StateObject(wrappedValue: clipboard)
        _tabManager = StateObject(wrappedValue: tabManager)
    }

    var body: some Scene {
        WindowGroup("Filo") {
            MainWindowView(
                tabManager: tabManager,
                settings: settings,
                scopeManager: scopeManager,
                clipboard: clipboard
            )
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            AppCommands(
                tabManager: tabManager,
                settings: settings,
                scopeManager: scopeManager
            )
        }

        Settings {
            SettingsView(settings: settings, scopeManager: scopeManager)
        }
    }
}
