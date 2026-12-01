import Foundation

/// One language decision for both sides of a meeting, rather than guessing for every chunk.
public struct MeetingLanguageSession: Sendable {
    public let configuredLanguage: String
    public private(set) var detectedLanguage: String?
    public init(language: String = "en") { configuredLanguage = language }
    public var languageHint: String? { configuredLanguage.isEmpty ? detectedLanguage : configuredLanguage }
    public mutating func accept(text: String, detectedLanguage: String?) {
        guard configuredLanguage.isEmpty, self.detectedLanguage == nil,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let detectedLanguage, !detectedLanguage.isEmpty else { return }
        self.detectedLanguage = detectedLanguage
    }
}
