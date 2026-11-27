import Foundation
import Testing

@testable import MonitorCore

@Suite("Questions at the end of a reply")
struct QuestionTests {
    static let now = Date(timeIntervalSince1970: 1_795_167_000)

    static func stop(_ session: String, message: Any?) -> Data {
        var fields: [String: Any] = ["hook_event_name": "Stop", "session_id": session, "background_tasks": []]
        if let message { fields["last_assistant_message"] = message }
        return try! JSONSerialization.data(withJSONObject: fields)
    }

    @Test("A reply ends with a question when its last character, past whitespace and Markdown marks, is ?")
    func detection() {
        #expect(HookHandler.endsWithQuestion("Which case do you mean?"))
        #expect(HookHandler.endsWithQuestion("Shall I commit it?\n\n"))
        #expect(HookHandler.endsWithQuestion("**Which one?**"))
        #expect(HookHandler.endsWithQuestion("Run `make?`"))
        #expect(!HookHandler.endsWithQuestion("Done. Tests pass."))
        #expect(!HookHandler.endsWithQuestion("Is it fixed? Yes, the tests pass."))
        #expect(!HookHandler.endsWithQuestion(""))
    }

    @Test("Stop writes the marker at the turn's end for a question and removes it for anything else")
    func marker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("q-\(UUID().uuidString)")
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(HookHandler.handle(stdin: Self.stop("s1", message: "Which one?"), store: store, now: Self.now) == .background(0))
        #expect(SubagentCounter.questionAskedAt(store: store, sessionId: "s1") == Self.now)
        _ = HookHandler.handle(stdin: Self.stop("s1", message: "Done."), store: store, now: Self.now)
        #expect(SubagentCounter.questionAskedAt(store: store, sessionId: "s1") == nil)
        _ = HookHandler.handle(stdin: Self.stop("s1", message: "Again?"), store: store, now: Self.now)
        _ = HookHandler.handle(stdin: Self.stop("s1", message: nil), store: store, now: Self.now)
        #expect(SubagentCounter.questionAskedAt(store: store, sessionId: "s1") == nil)
        _ = HookHandler.handle(stdin: Self.stop("s1", message: 42), store: store, now: Self.now)
        #expect(SubagentCounter.questionAskedAt(store: store, sessionId: "s1") == nil)
        let unsafe = Self.stop("../x", message: "Which?")
        guard case .ignored = HookHandler.handle(stdin: unsafe, store: store, now: Self.now) else {
            Issue.record("unsafe session id was not ignored"); return
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("x").path))
    }

    @Test("A question marks only an idle session waiting, and only when it is no older than the last state change")
    func apply() {
        let changed = Self.now
        func session(_ id: String, _ status: String, updated: Date? = changed) -> Session {
            Session(pid: 1, sessionId: id, cwd: "/w/\(id)", status: status, statusUpdatedAt: updated)
        }
        let asked: [String: Date] = [
            "idle": changed.addingTimeInterval(-1),
            "busy": changed,
            "stale": changed.addingTimeInterval(-Questions.tolerance - 1),
            "noTime": changed,
        ]
        let sessions = [session("idle", "idle"), session("busy", "busy"), session("stale", "idle"),
                        session("noTime", "idle", updated: nil), session("none", "idle")]
        let shown = Dictionary(uniqueKeysWithValues: Questions.apply(sessions) { asked[$0.sessionId] }.map { ($0.sessionId, $0) })
        #expect(shown["idle"]?.status == "waiting")
        #expect(shown["idle"]?.waitingFor == "question")
        #expect(shown["noTime"]?.status == "waiting")
        #expect(shown["busy"]?.status == "busy")
        #expect(shown["stale"]?.status == "idle")
        #expect(shown["none"]?.status == "idle")
        #expect(Summary.attentionCount(Array(shown.values)) == 2)
    }
}
