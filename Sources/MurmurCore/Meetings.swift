import Foundation

public enum MeetingSource: String, Codable, Sendable { case microphone, system, imported
    public var label: String { self == .microphone ? "You" : self == .system ? "Call audio" : "Imported" }
}
public struct MeetingSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var source: MeetingSource
    public var text: String
    public init(start: Double, source: MeetingSource, text: String) {
        id = UUID(); self.start = max(0, start); self.source = source; self.text = text
    }
    public var timestamp: String { String(format: "%02d:%02d", Int(start) / 60, Int(start) % 60) }
}
public enum MeetingTemplate: String, Codable, CaseIterable, Identifiable, Sendable {
    case general = "Meeting", oneOnOne = "1:1", lecture = "Lecture", interview = "Interview"
    public var id: Self { self }
    public var instruction: String {
        switch self {
        case .general: return "Use sections: Overview, Key points, Decisions, Action items, Open questions."
        case .oneOnOne: return "Use sections: Check-in, Progress, Challenges, Feedback, Next steps."
        case .lecture: return "Use sections: Main ideas, Concepts and definitions, Examples, Questions, Study tasks."
        case .interview: return "Use sections: Context, Questions and responses, Insights, Follow-up."
        }
    }
}
public struct MeetingMessage: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var question: String
    public var answer: String
    public init(question: String, answer: String) { self.question = question; self.answer = answer }
}
public struct Meeting: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var title = "Untitled meeting"
    public var notes = ""
    public var summary = ""
    public var template: MeetingTemplate = .general
    public var segments: [MeetingSegment] = []
    public var messages: [MeetingMessage] = []
    public var calendarEventID: String?
    public var meetingURL: URL?
    /// nil in older notes means the stable English default; empty means detect once.
    public var language: String?
    public var duration: Double = 0
    public init() {}
    public var hasContent: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    public var transcript: String {
        segments.sorted { $0.start < $1.start }.map { "[\($0.timestamp)] \($0.source.label): \($0.text)" }.joined(separator: "\n\n")
    }
    public func matches(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        [title, notes, summary, transcript].contains { $0.localizedStandardContains(query) }
    }
    public var markdown: String {
        "# \(title)\n\n\(date.formatted())\n\n## My notes\n\n\(notes)\n\n## Summary\n\n\(summary)\n\n## Transcript\n\n\(transcript)\n"
    }
}
/// Separate archive so upgrading the meeting workspace cannot rewrite legacy voice notes.
public struct MeetingArchive {
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("meetings.json") }
    public init(directory: URL) { self.directory = directory }
    public func load() throws -> [Meeting] {
        do { return try JSONDecoder().decode([Meeting].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }
    public func save(_ meeting: Meeting) throws -> [Meeting] {
        var all = try load()
        if let index = all.firstIndex(where: { $0.id == meeting.id }) { all[index] = meeting }
        else { all.insert(meeting, at: 0) }
        try write(all); return all
    }
    public func delete(_ id: UUID) throws -> [Meeting] {
        var all = try load(); all.removeAll { $0.id == id }; try write(all); return all
    }
    private func write(_ meetings: [Meeting]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(meetings).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
