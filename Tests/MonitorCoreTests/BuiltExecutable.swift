import Foundation

/// The `claude-monitor` executable built with the tests. Swift's native build system puts the test
/// resources beside it; Swift Build, the default from Xcode 27, puts them inside the `.xctest` bundle
/// that is beside it.
let builtExecutable: URL = {
    var folder = Bundle.module.bundleURL.deletingLastPathComponent()
    if let bundle = folder.pathComponents.lastIndex(where: { $0.hasSuffix(".xctest") }) {
        for _ in bundle..<folder.pathComponents.count { folder.deleteLastPathComponent() }
    }
    return folder.appendingPathComponent("claude-monitor")
}()
