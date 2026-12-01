import AppKit
import Foundation
@testable import TablePro
import Testing

@MainActor
struct DebugUpdateGateTests {
    @Test("The Debug test host has updating turned off")
    func debugBuildDisablesUpdating() {
        #expect(!SoftwareUpdater.isUpdatingEnabled)
    }

    @Test("The debug app leaves Check for Updates disabled")
    func manualChecksDisabledInDebug() {
        let item = NSMenuItem(title: "", action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")

        #expect(!UpdateCenter.shared.canCheckForUpdates)
        #expect(!AppDelegate().validateMenuItem(item))
    }

    @Test("A Debug plugin load does not start the plugin update pass")
    func pluginLoadSkipsTheUpdatePass() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugUpdateGateTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(
            builtInPluginsURL: nil,
            userPluginsDir: root.appendingPathComponent("Plugins", isDirectory: true)
        )

        manager.loadPlugins()
        await manager.waitForInitialLoad()

        #expect(manager.hasFinishedInitialLoad)
        #expect(manager.registryUpdateTask == nil)
    }
}
