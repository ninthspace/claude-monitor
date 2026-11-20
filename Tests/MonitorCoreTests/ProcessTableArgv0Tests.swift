import Darwin
import Foundation
import Testing

@testable import MonitorCore

@Suite("SystemProcessTable reads comm from argv[0]", .serialized)
struct ProcessTableArgv0Tests {
    @Test("A process whose argv[0] is claude but whose executable is sleep reports comm claude")
    func commIsArgv0Basename() throws {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/some/dir/claude"), strdup("30"), nil]
        defer { argv.forEach { free($0) } }
        let status = posix_spawn(&pid, "/bin/sleep", nil, nil, argv, environ)
        try #require(status == 0)
        defer {
            kill(pid, SIGKILL)
            var exitStatus: Int32 = 0
            waitpid(pid, &exitStatus, 0)
        }
        let entry = try #require(SystemProcessTable().process(pid))
        #expect(entry.comm == "claude")
        #expect(entry.executablePath == "/bin/sleep")
    }
}
