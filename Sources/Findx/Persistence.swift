import Foundation

enum Persistence {
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["FINDX_DATA_ROOT"] { let url = URL(fileURLWithPath: override); try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Findx", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return base
    }
    static var sessionURL: URL { root.appendingPathComponent("session.json") }
    static func load() throws -> SessionState {
        guard FileManager.default.fileExists(atPath: sessionURL.path) else { return .initial() }
        var state = try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: sessionURL))
        if state.preferences.colorRulesUserConfigured != true {
            state.preferences.colorRules = false
        }
        if state.templates.map(\.filename) == FileTemplate.legacyDefaultFilenames {
            state.templates = FileTemplate.defaults
        }
        try state.validate()
        return state
    }
    static func save(_ state: SessionState, to url: URL = sessionURL) throws {
        try state.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        // Preserve a previous valid generation for manual recovery.
        if let old = try? Data(contentsOf: url), (try? JSONDecoder().decode(SessionState.self, from: old)) != nil { try old.write(to: url.deletingLastPathComponent().appendingPathComponent("session.previous.json"), options: .atomic) }
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func log(_ message: String) {
        let entry = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        let url = root.appendingPathComponent("activity.log")
        if let handle = try? FileHandle(forWritingTo: url) { defer { try? handle.close() }; _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(entry.utf8)) }
        else { try? entry.write(to: url, atomically: true, encoding: .utf8) }
    }
}
