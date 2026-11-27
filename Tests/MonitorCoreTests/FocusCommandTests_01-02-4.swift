import Foundation
import Testing

/// `claude-monitor focus` with a bad argument prints its usage and exits 64, as the other usage errors do.
@Suite struct FocusCommandTests {
    static var executable: URL {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
    }

    @Test(arguments: [["focus"], ["focus", "abc"], ["focus", "1", "2"]])
    func usageErrorExits64(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = Self.executable
        process.arguments = arguments
        let error = Pipe()
        process.standardError = error
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 64)
        let text = String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(text.contains("usage: claude-monitor focus <pid>"))
    }
}
