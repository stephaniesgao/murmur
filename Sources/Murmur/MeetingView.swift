import AppKit
import SwiftUI
import MurmurCore
import UniformTypeIdentifiers

struct NotesView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var store: Store
    @ObservedObject private var meetings: MeetingController
    @State private var voiceNotes = false
    @State private var search = ""
    @State private var showsAISetup = false
    init(controller: DictationController, store: Store) {
        self.controller = controller; self.store = store
        _meetings = ObservedObject(wrappedValue: controller.meetings)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Notetaker").font(Theme.wordmark(22)).foregroundStyle(Theme.ink)
                Spacer()
                Button(voiceNotes ? "Meetings" : "Voice notes") { voiceNotes.toggle() }
                Button("Local AI") { showsAISetup = true }
            }.buttonStyle(PillButtonStyle(prominent: false, compact: true)).padding(14)
            Divider()
            if voiceNotes { VoiceNotesView(controller: controller, store: store) }
            else {
                HStack(spacing: 0) {
                    library.frame(width: 155)
                    Divider()
                    if let id = meetings.selectedID, meetings.selected != nil {
                        MeetingDetail(meetings: meetings, dictation: controller, id: id)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "waveform.and.mic").font(.system(size: 30)).foregroundStyle(Theme.accent)
                            Text("Stay in the conversation").font(.headline)
                            Text("Capture a call or an in-person conversation. Keep your thoughts beside a searchable transcript, then summarize it on this Mac.")
                                .multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                            Button("New meeting") { meetings.create() }.buttonStyle(PillButtonStyle())
                        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            if !meetings.error.isEmpty {
                HStack(alignment: .top) {
                    Text(meetings.error).font(.system(size: 11)).foregroundStyle(Theme.warm).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { meetings.error = "" }
                }.padding(10).background(Theme.warmSoft)
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $showsAISetup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("AI that stays on this Mac").font(.title2.bold())
                Text("Murmur uses Ollama with a downloaded local model for summaries and questions. Meeting content stays on your Mac. No account or API key is needed.")
                Text("1. Install and open Ollama.\n2. Download a local model such as llama3.2:3b.\n3. Disable cloud features in Ollama, then refresh here.")
                Link("Get Ollama", destination: URL(string: "https://ollama.com/download/mac")!)
                Text(meetings.aiStatus).foregroundStyle(Theme.muted)
                if !meetings.localModels.isEmpty {
                    Picker("Local model", selection: $meetings.model) { ForEach(meetings.localModels, id: \.self) { Text($0).tag($0) } }
                }
                HStack {
                    Button("Open Ollama") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Ollama.app")) }
                    Button("Refresh") { Task { await meetings.refreshModels() } }
                    Spacer()
                    Button("Done") { showsAISetup = false }
                }
            }.padding(24).frame(width: 440)
            .task { await meetings.refreshModels() }
        }
        .task { await meetings.refreshModels() }
    }
    private func importTranscript() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.plainText]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 5_000_000, let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                meetings.error = "Choose a nonempty UTF-8 transcript smaller than 5 MB."; return
            }
            meetings.create()
            if let id = meetings.selectedID { meetings.edit(id) {
                $0.title = url.deletingPathExtension().lastPathComponent
                $0.segments = [MeetingSegment(start: 0, source: .imported, text: text)]
            } }
        } catch { meetings.error = "Could not import transcript: \(error.localizedDescription)" }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { meetings.create() } label: { Label("New meeting", systemImage: "plus") }
                .buttonStyle(PillButtonStyle(prominent: false, compact: true)).disabled(meetings.busy)
            Button("Import transcript…", action: importTranscript).font(.system(size: 11)).disabled(meetings.busy)
            TextField("Search meetings", text: $search).textFieldStyle(.roundedBorder).accessibilityLabel("Search meetings")
            if meetings.busy {
                Button("Open recording") { meetings.selectedID = meetings.activeID }
                    .font(.system(size: 11)).foregroundStyle(Theme.warm)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(meetings.meetings.filter { $0.matches(search) }) { meeting in
                        Button { meetings.selectedID = meeting.id } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(meeting.title).font(.system(size: 12, weight: .semibold)).lineLimit(2).foregroundStyle(Theme.ink)
                                Text(meeting.date.formatted(date: .abbreviated, time: .omitted)).font(.system(size: 10)).foregroundStyle(Theme.muted)
                                if meeting.id == meetings.activeID { Text("● Active").font(.system(size: 10)).foregroundStyle(Theme.warm) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(meetings.selectedID == meeting.id ? Theme.chip : .clear))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if meetings.meetings.filter({ $0.matches(search) }).isEmpty {
                        Text(search.isEmpty ? "No meetings yet" : "No matches").font(.caption).foregroundStyle(Theme.muted).padding(.top, 12)
                    }
                }
            }
            Text("Saved on this Mac").font(.system(size: 10)).foregroundStyle(Theme.muted)
        }.padding(10).background(Theme.sidebar)
    }
}

private struct MeetingDetail: View {
    @ObservedObject var meetings: MeetingController
    @ObservedObject var dictation: DictationController
    let id: UUID
    @State private var tab = "My notes"
    @State private var callAudio = true
    @State private var question = ""
    @State private var transcriptQuery = ""
    @State private var confirmsDelete = false
    @State private var confirmsRegenerate = false
    private let tabs = ["My notes", "Transcript", "Summary", "Ask"]
    private var meeting: Meeting { meetings.meetings.first { $0.id == id } ?? Meeting() }
    private var active: Bool { meetings.activeID == id }
    private func binding(_ key: WritableKeyPath<Meeting, String>) -> Binding<String> {
        Binding(get: { meeting[keyPath: key] }, set: { value in meetings.edit(id) { $0[keyPath: key] = value } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Meeting title", text: binding(\.title)).font(.system(size: 18, weight: .semibold)).textFieldStyle(.plain).accessibilityLabel("Meeting title")
            HStack {
                Text(meeting.date.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text(duration(active ? meetings.elapsed : meeting.duration)).monospacedDigit()
            }.font(.system(size: 10)).foregroundStyle(Theme.muted)
            recordingControls
            Picker("Content", selection: $tab) { ForEach(tabs, id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
            Group {
                switch tab {
                case "My notes":
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Your notes stay separate from the transcript and summary. Changes save automatically.").font(.caption).foregroundStyle(Theme.muted)
                        TextEditor(text: binding(\.notes)).accessibilityLabel("My meeting notes").scrollContentBackground(.hidden)
                    }
                case "Transcript": transcript
                case "Summary": summary
                default: chat
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack(spacing: 10) {
                Menu("Copy") {
                    Button("Summary") { copy(meeting.summary) }
                    Button("Transcript") { copy(meeting.transcript) }
                    Button("My notes") { copy(meeting.notes) }
                    Button("All as Markdown") { copy(meeting.markdown) }
                }
                Button("Export…", action: export)
                Spacer()
                Button(role: .destructive) { confirmsDelete = true } label: { Image(systemName: "trash") }
                    .disabled(active || meetings.aiBusy).accessibilityLabel("Delete meeting")
            }.font(.system(size: 11))
        }
        .padding(14).foregroundStyle(Theme.ink)
        .id(id)
        .alert("Delete this meeting permanently?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) { meetings.delete(id) }; Button("Cancel", role: .cancel) {}
        } message: { Text("The notes, transcript and summary will be removed from this Mac.") }
        .alert("Replace the edited summary?", isPresented: $confirmsRegenerate) {
            Button("Regenerate") { meetings.generate(id) }; Button("Cancel", role: .cancel) {}
        } message: { Text("Your existing summary stays available if generation fails.") }
    }
    @ViewBuilder private var recordingControls: some View {
        if active {
            HStack {
                Circle().fill(meetings.state == .recording ? Theme.warm : Theme.muted).frame(width: 7, height: 7)
                Text(meetings.state == .recording ? "Recording" : meetings.state == .paused ? "Paused" : "Processing…").font(.caption)
                Spacer()
                if meetings.state == .recording {
                    Button("Pause") { Task { await meetings.pause() } }
                    Button("Stop") { Task { await meetings.stop() } }
                } else if meetings.state == .paused {
                    Button("Resume") { Task { await meetings.resume() } }
                    Button("Finish") { Task { await meetings.stop() } }
                }
            }.buttonStyle(PillButtonStyle(prominent: false, compact: true))
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Picker("Audio", selection: $callAudio) {
                        Text("Call + microphone").tag(true)
                        Text("In person (microphone)").tag(false)
                    }.labelsHidden().frame(maxWidth: 210)
                    Spacer()
                    Button(meeting.segments.isEmpty ? "Record" : "Resume") { Task { await meetings.start(includeSystem: callAudio) } }
                        .buttonStyle(PillButtonStyle(prominent: true, compact: true))
                        .disabled(meetings.busy || meetings.aiBusy || dictation.busy)
                }
                Text("Let everyone know before recording. Call mode captures audio playing on your Mac; headphones avoid duplicate voices.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
        }
    }
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find in transcript", text: $transcriptQuery).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(meeting.segments.sorted { $0.start < $1.start }.filter { transcriptQuery.isEmpty || $0.text.localizedStandardContains(transcriptQuery) }) { segment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(segment.timestamp) · \(segment.source.label)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                            Text(segment.text).font(.system(size: 12)).textSelection(.enabled)
                        }
                    }
                    if meeting.segments.isEmpty { Text(active ? "Listening… Transcript chunks appear as speech is recognized." : "Record a meeting to see its transcript.").foregroundStyle(Theme.muted).font(.caption) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Template", selection: Binding(get: { meeting.template }, set: { value in meetings.edit(id) { $0.template = value } })) {
                    ForEach(MeetingTemplate.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().disabled(meetings.aiBusy)
                Spacer()
                Button(meeting.summary.isEmpty ? "Generate" : "Regenerate") {
                    if meeting.summary.isEmpty { meetings.generate(id) } else { confirmsRegenerate = true }
                }.disabled(meetings.aiBusy || meetings.busy || meetings.model.isEmpty)
            }
            if meetings.aiBusy { aiProgress }
            if meetings.model.isEmpty { Text("Open Local AI to set up a model for summaries.").font(.caption).foregroundStyle(Theme.muted) }
            TextEditor(text: binding(\.summary)).scrollContentBackground(.hidden).accessibilityLabel("Meeting summary").disabled(meetings.aiBusy)
            Text("AI drafts can be wrong. Review names, decisions and tasks against the transcript.").font(.system(size: 10)).foregroundStyle(Theme.muted)
        }
    }
    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if meeting.messages.isEmpty {
                        Text("Ask about decisions, next steps or something you missed. Answers use this meeting’s transcript and your notes.").font(.caption).foregroundStyle(Theme.muted)
                    }
                    ForEach(meeting.messages) { message in
                        Text(message.question).font(.system(size: 12, weight: .semibold))
                        Text(message.answer).font(.system(size: 12)).textSelection(.enabled)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if meetings.aiBusy { aiProgress }
            HStack {
                TextField("Ask this meeting…", text: $question).textFieldStyle(.roundedBorder).onSubmit(ask)
                Button("Ask", action: ask).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || meetings.aiBusy || meetings.busy || meetings.model.isEmpty)
            }
            if meetings.model.isEmpty { Text("Open Local AI to set up meeting questions.").font(.caption).foregroundStyle(Theme.muted) }
        }
    }
    private var aiProgress: some View {
        HStack { ProgressView().controlSize(.small); Text("Thinking on this Mac…").font(.caption); Spacer(); Button("Cancel") { meetings.cancelAI() } }
    }
    private func ask() {
        let value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !meetings.aiBusy, !meetings.busy, !meetings.model.isEmpty else { return }
        meetings.generate(id, question: value); question = ""
    }
    private func duration(_ seconds: Double) -> String { String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
    private func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    private func export() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = meeting.title.replacingOccurrences(of: "/", with: "-") + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try meeting.markdown.write(to: url, atomically: true, encoding: .utf8) }
        catch { meetings.error = "Could not export meeting: \(error.localizedDescription)" }
    }
}
