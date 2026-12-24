import AppKit
import FiloCore
import SwiftUI

final class FiloAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let settings = AppSettings.shared
            FloatingShelfController.shared.start(settings: settings)
            GlobalHotKeyManager.shared.register(shortcut: settings.globalSearchShortcut) {
                LightningSearchPanelController.shared.toggle()
            }
            // Warm up local Lightning Search index in background
            let roots = LocalFileIndex.shared.defaultIndexRoots(scopeManager: SecurityScopeManager.shared)
            LocalFileIndex.shared.rebuildIndex(roots: roots)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ArchivePreviewCache.shared.cleanup()
        ArchiveExtractor.cleanupStagingDirectory()
        DmgMounter.shared.detachAll()
        Task { @MainActor in
            GlobalHotKeyManager.shared.unregister()
            FloatingShelfController.shared.stop()
            SecurityScopeManager.shared.stopAllActiveScopes()
        }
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
