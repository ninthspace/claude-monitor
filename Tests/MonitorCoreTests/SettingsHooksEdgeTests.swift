import Foundation
import Testing

@testable import MonitorCore

@Suite("Settings merge edge cases")
struct SettingsHooksEdgeTests {
    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    @Test("A settings file whose parent directory does not exist is created with its directory, mode 0600")
    func missingParentDirectoryIsCreated() throws {
        let home = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        let wrote = try SettingsHooks.install(
            settings: settings, command: SettingsHooks.hookCommand(binary: "/b/claude-monitor"),
            monitorDir: home.appendingPathComponent(".claude/monitor"))
        #expect(wrote)
        #expect(SettingsHooks.installed(settings: settings))
        let mode = try FileManager.default.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test("A dangling symlink is an error and stays a symlink")
    func danglingSymlinkIsAnError() throws {
        let home = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(atPath: settings.path, withDestinationPath: home.appendingPathComponent("gone.json").path)
        #expect(throws: SettingsHooksError.self) {
            try SettingsHooks.install(settings: settings, command: "x claude-monitor hook", monitorDir: home.appendingPathComponent("m"))
        }
        let type = try FileManager.default.attributesOfItem(atPath: settings.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("gone.json").path))
    }
}
