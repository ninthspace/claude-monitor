import Foundation
import Testing

@testable import MonitorCore

@Suite("Hook ids are store-safe")
struct HookIDValidationTests {
    static func payload(_ fields: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: fields)
    }

    @Test("A NUL or other unsafe id is ignored and never reaches the store root")
    func unsafeIDsIgnored() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hookid-\(UUID().uuidString)")
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        let keep = Self.payload(["hook_event_name": "SubagentStart", "session_id": "keep", "agent_id": "a1",
                                 "agent_type": "general-purpose", "transcript_path": "/t/keep.jsonl"])
        #expect(HookHandler.handle(stdin: keep, store: store, now: now) == .created)
        for bad in ["\u{0}", "a\u{0}b", "x.stopped", ".tmp-1-2", "\n", String(repeating: "a", count: 129)] {
            for event in ["SubagentStart", "SubagentStop", "SessionEnd"] {
                let asSession = Self.payload(["hook_event_name": event, "session_id": bad, "agent_id": "a3",
                                              "agent_type": "general-purpose", "transcript_path": "/t/x.jsonl"])
                let asAgent = Self.payload(["hook_event_name": event, "session_id": "keep", "agent_id": bad,
                                            "agent_type": "general-purpose", "transcript_path": "/t/x.jsonl"])
                if case .ignored = HookHandler.handle(stdin: asSession, store: store, now: now) {} else {
                    Issue.record("session_id \(bad.debugDescription) on \(event) was not ignored")
                }
                if event != "SessionEnd", case .ignored = HookHandler.handle(stdin: asAgent, store: store, now: now) {} else if event != "SessionEnd" {
                    Issue.record("agent_id \(bad.debugDescription) on \(event) was not ignored")
                }
            }
        }
        let rootNames = try FileManager.default.contentsOfDirectory(atPath: store.path)
        #expect(rootNames == ["keep"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent("keep").path) == ["a1"])
    }
}
