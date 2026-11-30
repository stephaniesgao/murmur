import Foundation

public struct ScheduledMeeting: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let calendarName: String
    public let joinURL: URL?
    public init(id: String, title: String, start: Date, end: Date, calendarName: String, joinURL: URL?) {
        self.id = id; self.title = title; self.start = start; self.end = end
        self.calendarName = calendarName; self.joinURL = joinURL
    }
    public func isCurrent(at now: Date) -> Bool { start <= now && end > now }
    public func isStartingSoon(at now: Date) -> Bool { start > now && start.timeIntervalSince(now) <= 600 }
    /// Only known HTTPS conferencing links are offered as a one-click Join action.
    public static func conferenceURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap(\.url).first { url in
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
            return host == "meet.google.com" || host == "zoom.us" || host.hasSuffix(".zoom.us") ||
                host == "teams.microsoft.com" || host == "teams.live.com" || host.hasSuffix(".webex.com")
        }
    }
}

public struct GoogleCalendarEvent: Decodable, Sendable {
    public struct EventTime: Decodable, Sendable { public let dateTime: String?; public let date: String? }
    public struct Attendee: Decodable, Sendable { public let isSelf: Bool?; public let responseStatus: String?
        enum CodingKeys: String, CodingKey { case isSelf = "self", responseStatus }
    }
    public struct Conference: Decodable, Sendable {
        public struct Entry: Decodable, Sendable { public let uri: String? }
        public let entryPoints: [Entry]?
    }
    public let id: String
    public let iCalUID: String?
    public let summary: String?
    public let status: String?
    public let start: EventTime?
    public let end: EventTime?
    public let hangoutLink: String?
    public let location: String?
    public let description: String?
    public let attendees: [Attendee]?
    public let conferenceData: Conference?
    public func scheduled(calendarID: String, calendarName: String, now: Date) -> ScheduledMeeting? {
        guard status != "cancelled", let startText = start?.dateTime, let endText = end?.dateTime,
              let start = Self.parseDate(startText), let end = Self.parseDate(endText), end > now,
              !(attendees?.contains { $0.isSelf == true && $0.responseStatus == "declined" } ?? false) else { return nil }
        let links = ([hangoutLink] + (conferenceData?.entryPoints?.map(\.uri) ?? []) + [location, description]).compactMap { $0 }.joined(separator: "\n")
        return ScheduledMeeting(id: (iCalUID ?? (calendarID + "|" + id)) + "|" + String(start.timeIntervalSince1970), title: summary ?? "Untitled meeting", start: start, end: end,
            calendarName: calendarName, joinURL: ScheduledMeeting.conferenceURL(in: links))
    }
    private static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ISO8601DateFormatter().date(from: text) ?? fractional.date(from: text)
    }
}
