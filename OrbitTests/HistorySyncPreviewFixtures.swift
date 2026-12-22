/// JSON as the history sync script prints it, shared by the suites that read it.
enum HistorySyncPreviewFixtures {

    static func row(code: String, title: String, note: String = "null") -> String {
        """
        {"project": "Rover", "code": "\(code)", "title": "\(title)", "status": "done",
         "priority": 2, "client_note": \(note), "client_note_at": "2026-12-19T15:26:01Z",
         "created_at": "2026-12-19T15:26:01Z", "updated_at": null}
        """
    }

    static var acme: String {
        """
        {"workspace": "Acme Robotics", "blocked": false, "reasons": [], "warnings": ["Old snapshot"],
         "last_synced_at": null, "snapshot_latest": "2026-12-19T15:26:01Z", "hash": "aaaa",
         "counts": {"insert": 1, "update": 1, "delete": 1, "unchanged": 4},
         "inserts": [\(row(code: "ROV-1", title: "Add arm", note: "\"Arm added\""))],
         "updates": [\(row(code: "ROV-2", title: "Fix wheel", note: "\"Wheel fixed\""))],
         "deletes": [\(row(code: "ROV-3", title: "Old task"))],
         "no_note": [\(row(code: "ROV-4", title: "Internal one")), \(row(code: "ROV-5", title: "Internal two"))],
         "sensitive": [{"project": "Rover", "code": "ROV-1", "fields": ["client_note"],
                        "kinds": ["email"], "allowed": false}]}
        """
    }

    static var globex: String {
        """
        {"workspace": "Globex", "blocked": true, "reasons": ["Unreviewed sensitive text"], "warnings": [],
         "last_synced_at": "2026-12-19T15:26:01Z", "snapshot_latest": null, "hash": "bbbb",
         "counts": {"insert": 7, "update": 5, "delete": 3, "unchanged": 2},
         "inserts": [], "updates": [], "deletes": [], "no_note": [], "sensitive": []}
        """
    }

    static func workspace(_ name: String, blocked: Bool, insert: Int = 0) -> String {
        """
        {"workspace": "\(name)", "blocked": \(blocked), "reasons": [], "warnings": [],
         "last_synced_at": null, "snapshot_latest": null, "hash": "cccc",
         "counts": {"insert": \(insert), "update": 0, "delete": 0, "unchanged": 0},
         "inserts": [], "updates": [], "deletes": [], "no_note": [], "sensitive": []}
        """
    }

    static func preview(pendingInbox: Int = 0,
                        snapshotLatest: String = "\"2026-12-19T15:26:01Z\"",
                        workspaces: [String]? = nil) -> String {
        """
        {"host": "example-host.neon.tech", "hash": "0123456789abcdef",
         "pending_inbox": \(pendingInbox), "snapshot_latest": \(snapshotLatest),
         "warnings": ["Global warning"],
         "purges": [{"workspace": "Initech", "rows": 3, "in_neon": true}],
         "workspaces": [\((workspaces ?? [acme, globex]).joined(separator: ","))]}
        """
    }
}
